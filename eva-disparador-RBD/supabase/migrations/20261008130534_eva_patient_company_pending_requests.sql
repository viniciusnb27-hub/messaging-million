begin;

create function private.eva_patient_company_cnpj_valid(p_cnpj text)
returns boolean
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_sum integer;
  v_index integer;
  v_remainder integer;
  v_digit integer;
  v_expected integer;
  v_weights_one integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  v_weights_two integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
begin
  if p_cnpj is null or p_cnpj !~ '^[0-9A-Z]{12}[0-9]{2}$' then
    return false;
  end if;
  if p_cnpj ~ '^[0-9]{14}$' then
    return private.eva_cnpj_checksum_valid(p_cnpj);
  end if;
  v_sum := 0;
  for v_index in 1..12 loop
    v_sum := v_sum + (ascii(substr(p_cnpj,v_index,1))-48) * v_weights_one[v_index];
  end loop;
  v_remainder := v_sum % 11;
  v_expected := case when v_remainder < 2 then 0 else 11-v_remainder end;
  if substr(p_cnpj,13,1)::integer <> v_expected then return false; end if;
  v_sum := 0;
  for v_index in 1..13 loop
    v_digit := case when v_index = 13 then v_expected
      else ascii(substr(p_cnpj,v_index,1))-48 end;
    v_sum := v_sum + v_digit * v_weights_two[v_index];
  end loop;
  v_remainder := v_sum % 11;
  v_expected := case when v_remainder < 2 then 0 else 11-v_remainder end;
  return substr(p_cnpj,14,1)::integer = v_expected;
end;
$$;
revoke all on function private.eva_patient_company_cnpj_valid(text) from public, anon, authenticated, service_role;

create function private.eva_patient_company_declared_valid(p_declaration jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_typeof(p_declaration) = 'object'
    and (select count(*) from jsonb_object_keys(p_declaration)) = 7
    and p_declaration ?& array['companyName','tradeName','address','municipality','uf','cep','dataSource']
    and p_declaration->>'dataSource' = 'USER_SUPPLIED_REFERENCE'
    and jsonb_typeof(p_declaration->'companyName') = 'string'
    and length(btrim(p_declaration->>'companyName')) between 3 and 180
    and (p_declaration->>'companyName') !~ '[[:cntrl:]]'
    and (p_declaration->'tradeName' = 'null'::jsonb or (jsonb_typeof(p_declaration->'tradeName') = 'string'
      and length(p_declaration->>'tradeName') <= 140 and (p_declaration->>'tradeName') !~ '[[:cntrl:]]'))
    and (p_declaration->'address' = 'null'::jsonb or (jsonb_typeof(p_declaration->'address') = 'string'
      and length(p_declaration->>'address') <= 180 and (p_declaration->>'address') !~ '[[:cntrl:]]'))
    and (p_declaration->'municipality' = 'null'::jsonb or (jsonb_typeof(p_declaration->'municipality') = 'string'
      and length(p_declaration->>'municipality') <= 100 and (p_declaration->>'municipality') !~ '[[:cntrl:]]'))
    and (p_declaration->'uf' = 'null'::jsonb or (jsonb_typeof(p_declaration->'uf') = 'string'
      and p_declaration->>'uf' ~ '^[A-Z]{2}$'))
    and (p_declaration->'cep' = 'null'::jsonb or (jsonb_typeof(p_declaration->'cep') = 'string'
      and p_declaration->>'cep' ~ '^(?:[0-9]{8}|[0-9]{5}-[0-9]{3})$')), false);
$$;
revoke all on function private.eva_patient_company_declared_valid(jsonb) from public, anon, authenticated, service_role;

-- A patient may record intent to associate their already verified personal
-- account with a company. This is only a pending request: a CNPJ does not
-- establish company ownership, membership, a tenant, or clinical eligibility.
create table private.eva_patient_company_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  cnpj_digits text not null check (private.eva_patient_company_cnpj_valid(cnpj_digits)),
  declared_company jsonb check (declared_company is null or private.eva_patient_company_declared_valid(declared_company)),
  status text not null default 'PENDING_DOCUMENTS'
    check (status = 'PENDING_DOCUMENTS'),
  required_docs text[] not null default array[
    'latest_articles_of_association',
    'mobimedical_adherence_term',
    'mobimedical_contract'
  ]::text[]
    check (required_docs = array[
      'latest_articles_of_association',
      'mobimedical_adherence_term',
      'mobimedical_contract'
    ]::text[]),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, cnpj_digits)
);
create index eva_patient_company_requests_user_pending_idx
  on private.eva_patient_company_requests(user_id, created_at desc)
  where status = 'PENDING_DOCUMENTS';

-- The pending submission is a governed business write, even though it grants
-- no company ownership or clinical access.
insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,
  requires_human_approval,external_effect,active
) values (
  'patient.company.pending_request','PATIENT','PATIENT_COMPANY_REQUEST','CUSTOM',
  'patient.self','HIGH',false,false,true
) on conflict(command_type) do nothing;

-- Append-only event receipts contain no CPF, company name, or uploaded content.
create table private.eva_patient_company_request_events (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references private.eva_patient_company_requests(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  event_type text not null check (event_type in ('SUBMITTED', 'SUBMISSION_REPLAYED')),
  occurred_at timestamptz not null default now()
);
create index eva_patient_company_request_events_request_idx
  on private.eva_patient_company_request_events(request_id, occurred_at, id);

-- Lookup throttling stores only an HMACed ingress fingerprint, never the IP or
-- CNPJ. The server-only caller computes this purpose-bound fingerprint.
create table private.eva_patient_company_lookup_budgets (
  ip_hash text primary key check (ip_hash ~ '^[0-9a-f]{64}$'),
  window_started_at timestamptz not null default now(),
  request_count integer not null default 0 check (request_count between 0 and 11),
  updated_at timestamptz not null default now()
);

alter table private.eva_patient_company_requests enable row level security;
alter table private.eva_patient_company_request_events enable row level security;
alter table private.eva_patient_company_lookup_budgets enable row level security;
revoke all on private.eva_patient_company_requests,
  private.eva_patient_company_request_events,
  private.eva_patient_company_lookup_budgets from public, anon, authenticated, service_role;

create function public.eva_patient_company_request(p_action text, p_payload jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_cnpj text;
  v_cpf text;
  v_identity_cpf text;
  v_declared_input jsonb;
  v_declared_company jsonb;
  v_request private.eva_patient_company_requests%rowtype;
  v_company_empresa uuid;
  v_product uuid;
  v_command_id uuid;
  v_count integer;
  v_inserted boolean := false;
begin
  if v_user is null
    or not coalesce(private.eva_patient_plan_actor(v_user), false) then
    raise exception 'patient_company_request_denied' using errcode = '42501';
  end if;
  select a.empresa_id into v_company_empresa
    from private.eva_patient_auth_accounts a where a.user_id = v_user for update;
  if not found
    or not coalesce(private.eva_patient_auth_scoped(v_user, v_company_empresa), false)
    or not coalesce(private.eva_patient_auth_session_allowed(), false) then
    raise exception 'patient_company_request_denied' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) is distinct from 'object' then
    raise exception 'patient_company_request_invalid' using errcode = '22023';
  end if;

  if p_action = 'list' then
    if p_payload <> '{}'::jsonb then
      raise exception 'patient_company_request_invalid' using errcode = '22023';
    end if;
    return jsonb_build_object('requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', r.id,
        'cnpj', r.cnpj_digits,
        'declaredCompany', r.declared_company,
        'status', r.status,
        'requiredDocuments', to_jsonb(r.required_docs),
        'createdAt', r.created_at,
        'updatedAt', r.updated_at
      ) order by r.created_at desc, r.id)
      from private.eva_patient_company_requests r
      where r.user_id = v_user and r.status = 'PENDING_DOCUMENTS'
    ), '[]'::jsonb));
  elsif p_action = 'submit' then
    if (select count(*) from jsonb_object_keys(p_payload)) not between 2 and 3
      or not (p_payload ? 'cnpj')
      or not (p_payload ? 'responsible_cpf')
      or jsonb_typeof(p_payload->'cnpj') is distinct from 'string'
      or jsonb_typeof(p_payload->'responsible_cpf') is distinct from 'string'
      or exists(select 1 from jsonb_object_keys(p_payload) as keys(key_name)
        where key_name not in ('cnpj','responsible_cpf','declared_company')) then
      raise exception 'patient_company_request_invalid' using errcode = '22023';
    end if;
    v_cnpj := p_payload->>'cnpj';
    v_cpf := regexp_replace(p_payload->>'responsible_cpf', '[^0-9]', '', 'g');
    if length(v_cnpj) <> 14 or not private.eva_patient_company_cnpj_valid(v_cnpj)
      or (p_payload->>'responsible_cpf') !~ '^[0-9./ -]+$'
      or length(v_cpf) <> 11 or not private.eva_clinic_valid_cpf(v_cpf) then
      raise exception 'patient_company_request_invalid' using errcode = '22023';
    end if;
    select regexp_replace(coalesce(i.cpf_digits, ''), '[^0-9]', '', 'g')
      into v_identity_cpf
      from public.eva_identity_profiles i
      where i.user_id = v_user and i.status = 'active' and i.eva_role = 'client';
    if v_identity_cpf is distinct from v_cpf then
      raise exception 'patient_company_responsible_identity_mismatch' using errcode = '42501';
    end if;

    v_declared_input := p_payload->'declared_company';
    if v_declared_input is not null and v_declared_input <> 'null'::jsonb then
      if jsonb_typeof(v_declared_input) is distinct from 'object'
        or exists(select 1 from jsonb_object_keys(v_declared_input) as keys(key_name)
          where key_name not in ('companyName','tradeName','address','municipality','uf','cep'))
        or exists(select 1 from jsonb_each(v_declared_input) as fields(field_name, field_value)
          where fields.field_value <> 'null'::jsonb and jsonb_typeof(fields.field_value) is distinct from 'string') then
        raise exception 'patient_company_request_invalid' using errcode = '22023';
      end if;
      if not private.eva_patient_company_declared_valid(jsonb_build_object(
        'companyName', v_declared_input->'companyName',
        'tradeName', coalesce(v_declared_input->'tradeName','null'::jsonb),
        'address', coalesce(v_declared_input->'address','null'::jsonb),
        'municipality', coalesce(v_declared_input->'municipality','null'::jsonb),
        'uf', coalesce(v_declared_input->'uf','null'::jsonb),
        'cep', coalesce(v_declared_input->'cep','null'::jsonb),
        'dataSource','USER_SUPPLIED_REFERENCE'
      )) then
        raise exception 'patient_company_request_invalid' using errcode = '22023';
      end if;
      v_declared_company := jsonb_build_object(
        'companyName', btrim(v_declared_input->>'companyName'),
        'tradeName', nullif(btrim(v_declared_input->>'tradeName'), ''),
        'address', nullif(btrim(v_declared_input->>'address'), ''),
        'municipality', nullif(btrim(v_declared_input->>'municipality'), ''),
        'uf', nullif(btrim(v_declared_input->>'uf'), ''),
        'cep', case when v_declared_input->'cep' = 'null'::jsonb then null else replace(v_declared_input->>'cep','-','') end,
        'dataSource', 'USER_SUPPLIED_REFERENCE'
      );
    end if;

    select * into v_request
      from private.eva_patient_company_requests r
      where r.user_id = v_user and r.cnpj_digits = v_cnpj
      for update;
    if found then
      v_inserted := false;
    else
      select count(*) into v_count from private.eva_patient_company_requests r
        where r.user_id = v_user and r.status = 'PENDING_DOCUMENTS';
      if v_count >= 10 then
        raise exception 'patient_company_request_limit' using errcode = '54000';
      end if;
      insert into private.eva_patient_company_requests(user_id, cnpj_digits, declared_company)
        values (v_user, v_cnpj, v_declared_company)
        returning * into v_request;
      if not exists(select 1 from public.eva_command_catalog c
        where c.command_type='patient.company.pending_request'
          and c.domain='PATIENT' and c.record_type='PATIENT_COMPANY_REQUEST'
          and c.mutation_mode='CUSTOM' and c.required_capability='patient.self'
          and c.risk_class='HIGH' and not c.requires_human_approval
          and not c.external_effect and c.active) then
        raise exception 'patient_company_request_catalog_mismatch';
      end if;
      select p.id into v_product from public.eva_products p
        where p.code='MOBIMEDICAL' and p.status='active';
      if v_product is null then raise exception 'patient_company_request_product_unavailable'; end if;
      v_command_id := gen_random_uuid();
      insert into public.eva_commands(
        id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,
        idempotency_key,payload,status,required_capability,risk_class,
        external_effect,actor_user_id,result
      ) values (
        v_command_id,v_company_empresa,v_product,'patient.company.pending_request',
        'PATIENT_COMPANY_REQUEST',v_request.id,v_request.id::text,
        jsonb_build_object('action','submit','status',v_request.status),
        'EXECUTED','patient.self','HIGH',false,v_user,
        jsonb_build_object('status',v_request.status)
      );
      perform private.eva_emit_event_for_command(
        v_command_id,jsonb_build_object('status',v_request.status)
      );
      v_inserted := true;
    end if;
    insert into private.eva_patient_company_request_events(request_id, actor_user_id, event_type)
      values (v_request.id, v_user, case when v_inserted then 'SUBMITTED' else 'SUBMISSION_REPLAYED' end);
    return jsonb_build_object(
      'request', jsonb_build_object(
        'id', v_request.id,
        'cnpj', v_request.cnpj_digits,
        'declaredCompany', v_request.declared_company,
        'status', v_request.status,
        'requiredDocuments', to_jsonb(v_request.required_docs),
        'createdAt', v_request.created_at,
        'updatedAt', v_request.updated_at
      ),
      'replayed', not v_inserted,
      'externalEffects', false
    );
  else
    raise exception 'patient_company_request_invalid' using errcode = '22023';
  end if;
end;
$$;
revoke all on function public.eva_patient_company_request(text, jsonb) from public, anon, service_role;
grant execute on function public.eva_patient_company_request(text, jsonb) to authenticated;

create function public.eva_patient_company_lookup_budget(p_ip_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
  v_reset timestamptz;
begin
  if coalesce(auth.jwt()->>'role', '') is distinct from 'service_role'
    or coalesce(p_ip_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_company_lookup_budget_denied' using errcode = '42501';
  end if;
  insert into private.eva_patient_company_lookup_budgets(ip_hash, window_started_at, request_count)
    values (p_ip_hash, now(), 1)
  on conflict (ip_hash) do update
    set window_started_at = case
          when private.eva_patient_company_lookup_budgets.window_started_at <= now() - interval '1 hour' then now()
          else private.eva_patient_company_lookup_budgets.window_started_at end,
        request_count = case
          when private.eva_patient_company_lookup_budgets.window_started_at <= now() - interval '1 hour' then 1
          else least(private.eva_patient_company_lookup_budgets.request_count + 1, 11) end,
        updated_at = now()
  returning request_count, window_started_at into v_count, v_reset;
  return jsonb_build_object('allowed', v_count <= 10, 'remaining', greatest(0, 10 - v_count),
    'resetAt', v_reset + interval '1 hour');
end;
$$;
revoke all on function public.eva_patient_company_lookup_budget(text) from public, anon, authenticated;
grant execute on function public.eva_patient_company_lookup_budget(text) to service_role;

notify pgrst, 'reload schema';
commit;
