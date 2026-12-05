-- EVA CLIENT/Clinic operating model.
-- CLIENT remains the single person identity authority; patient is a clinical context only.
-- Provider mutations are not performed by this migration. Browser DML stays denied.

begin;

create table if not exists public.eva_client_auth_links (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  client_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','SUSPENDED','REVOKED')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,client_id),
  unique(empresa_id,user_id)
);

create table if not exists public.eva_client_relationships (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  responsible_client_id uuid not null,
  beneficiary_client_id uuid not null,
  relationship_type text not null check (relationship_type in ('PAYER','DEPENDENT','BENEFICIARY','GUARDIAN')),
  status text not null default 'ACTIVE' check (status in ('ACTIVE','SUSPENDED','ENDED')),
  valid_from timestamptz not null default now(),
  valid_until timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (responsible_client_id <> beneficiary_client_id or relationship_type='PAYER'),
  check (valid_until is null or valid_until >= valid_from)
);

create unique index if not exists eva_client_relationship_active_unique
  on public.eva_client_relationships(
    empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type
  ) where status='ACTIVE';

create table if not exists public.eva_clinic_entitlements (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null,
  entitlement_type text not null,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','SUSPENDED','EXPIRED','CONSUMED')),
  remaining_uses integer,
  valid_from timestamptz not null default now(),
  valid_until timestamptz,
  source_ref text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (remaining_uses is null or remaining_uses >= 0),
  check (valid_until is null or valid_until >= valid_from)
);

create index if not exists eva_clinic_entitlements_active_idx
  on public.eva_clinic_entitlements(empresa_id,product_id,client_id,status,valid_until);

create table if not exists public.eva_clinic_provider_bindings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null,
  provider_key text not null,
  provider_client_ref_hash text not null,
  provider_client_ref_hint text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','STALE','REVOKED')),
  last_verified_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,product_id,client_id,provider_key)
);

create table if not exists public.eva_clinic_appointment_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  beneficiary_client_id uuid not null,
  responsible_client_id uuid,
  requested_specialty text not null,
  requested_date date not null,
  requested_time text not null,
  requested_doctor text,
  logical_key text not null,
  status text not null default 'AWAITING_PROVIDER_RECHECK' check (
    status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED','COMMIT_PENDING','CONFIRMED','REJECTED','UNKNOWN')
  ),
  availability_checked_at timestamptz,
  provider_key text not null default 'MOBIMEDICAL',
  provider_reference text,
  appointment_id uuid references public.appointments(id) on delete set null,
  safe_error text,
  effect_allowed boolean not null default false,
  idempotency_key text not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,logical_key),
  unique(empresa_id,idempotency_key)
);

create index if not exists eva_clinic_appointment_requests_status_idx
  on public.eva_clinic_appointment_requests(empresa_id,status,requested_date,created_at);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('clinic.auth-link.upsert','CLINIC','AUTH_LINK','UPSERT_RECORD','org.manage','HIGH',true,false),
  ('clinic.relationship.upsert','CLINIC','CLIENT_RELATIONSHIP','UPSERT_RECORD','org.manage','HIGH',false,false),
  ('clinic.entitlement.upsert','CLINIC','ENTITLEMENT','UPSERT_RECORD','org.manage','HIGH',false,false),
  ('clinic.provider-binding.upsert','CLINIC','PROVIDER_BINDING','UPSERT_RECORD','org.manage','HIGH',false,false),
  ('clinic.appointment.request','CLINIC','APPOINTMENT_REQUEST','UPSERT_RECORD','org.read','HIGH',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

create or replace function private.eva_current_client_id(p_empresa_id uuid,p_user_id uuid default auth.uid())
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select l.client_id
  from public.eva_client_auth_links l
  where l.empresa_id=p_empresa_id and l.user_id=p_user_id and l.status='ACTIVE'
  limit 1;
$$;
revoke all on function private.eva_current_client_id(uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_client_relationship_active(
  p_empresa_id uuid,
  p_product_id uuid,
  p_responsible_client_id uuid,
  p_beneficiary_client_id uuid
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_responsible_client_id=p_beneficiary_client_id or exists(
    select 1 from public.eva_client_relationships r
    where r.empresa_id=p_empresa_id
      and r.product_id=p_product_id
      and r.responsible_client_id=p_responsible_client_id
      and r.beneficiary_client_id=p_beneficiary_client_id
      and r.status='ACTIVE'
      and r.valid_from<=now()
      and (r.valid_until is null or r.valid_until>=now())
  );
$$;
revoke all on function private.eva_client_relationship_active(uuid,uuid,uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_client_has_entitlement(
  p_empresa_id uuid,
  p_product_id uuid,
  p_client_id uuid,
  p_entitlement_type text default null
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists(
    select 1 from public.eva_clinic_entitlements e
    where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=p_client_id
      and e.status='ACTIVE' and e.valid_from<=now() and (e.valid_until is null or e.valid_until>=now())
      and (e.remaining_uses is null or e.remaining_uses>0)
      and (p_entitlement_type is null or e.entitlement_type=p_entitlement_type)
  );
$$;
revoke all on function private.eva_client_has_entitlement(uuid,uuid,uuid,text) from public,anon,authenticated;

create or replace function private.eva_can_operate_beneficiary(
  p_empresa_id uuid,
  p_product_id uuid,
  p_beneficiary_client_id uuid,
  p_user_id uuid default auth.uid()
) returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare v_responsible uuid;
begin
  if p_user_id is null then return false; end if;
  if private.eva_has_capability(p_empresa_id,'org.manage',p_user_id) then return true; end if;
  v_responsible:=private.eva_current_client_id(p_empresa_id,p_user_id);
  if v_responsible is null then return false; end if;
  return private.eva_client_relationship_active(
    p_empresa_id,p_product_id,v_responsible,p_beneficiary_client_id
  ) and private.eva_client_has_entitlement(p_empresa_id,p_product_id,p_beneficiary_client_id,null);
end;
$$;
revoke all on function private.eva_can_operate_beneficiary(uuid,uuid,uuid,uuid) from public,anon,authenticated;

create or replace function public.eva_clinic_auth_link_upsert(
  p_empresa_id uuid,p_client_id uuid,p_user_id uuid,p_status text default 'ACTIVE',p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_id uuid:=gen_random_uuid(); v_cmd jsonb; v_row public.eva_client_auth_links;
begin
  if not private.eva_has_capability(p_empresa_id,'org.manage',auth.uid()) then
    raise exception 'Clinic auth-link management denied' using errcode='42501';
  end if;
  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.auth-link.upsert','clinic.auth_link',v_id,null,
    jsonb_build_object('id',v_id,'title','Vínculo Auth ↔ CLIENT','status',p_status,'metadata',jsonb_build_object('clientId',p_client_id,'userId',p_user_id)),
    'CLEVEL_DECISION',coalesce(nullif(p_reason,''),v_id::text),false
  );
  if coalesce(v_cmd#>>'{command,status}','')='PENDING_APPROVAL' then return v_cmd; end if;
  insert into public.eva_client_auth_links(id,empresa_id,client_id,user_id,status,created_by)
  values(v_id,p_empresa_id,p_client_id,p_user_id,p_status,auth.uid())
  on conflict(empresa_id,client_id) do update set user_id=excluded.user_id,status=excluded.status,updated_at=now()
  returning * into v_row;
  return jsonb_build_object('command',v_cmd->'command','authLink',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_relationship_upsert(
  p_empresa_id uuid,
  p_product_id uuid,
  p_responsible_client_id uuid,
  p_beneficiary_client_id uuid,
  p_relationship_type text,
  p_status text default 'ACTIVE',
  p_valid_until timestamptz default null,
  p_metadata jsonb default '{}'::jsonb,
  p_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_id uuid:=coalesce(p_id,gen_random_uuid()); v_cmd jsonb; v_row public.eva_client_relationships;
begin
  if not private.eva_has_capability(p_empresa_id,'org.manage',auth.uid()) then
    raise exception 'Clinic relationship management denied' using errcode='42501';
  end if;
  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.relationship.upsert','clinic.client_relationship',v_id,p_product_id,
    jsonb_build_object(
      'id',v_id,'title','Relação CLIENT','status',p_status,
      'customerId',p_beneficiary_client_id,
      'metadata',coalesce(p_metadata,'{}'::jsonb)||jsonb_build_object(
        'responsibleClientId',p_responsible_client_id,'beneficiaryClientId',p_beneficiary_client_id,'relationshipType',p_relationship_type
      )
    ),
    'CLINIC_OPERATION',v_id::text,false
  );
  insert into public.eva_client_relationships(
    id,empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,
    valid_until,metadata,created_by,updated_by
  ) values (
    v_id,p_empresa_id,p_product_id,p_responsible_client_id,p_beneficiary_client_id,p_relationship_type,p_status,
    p_valid_until,coalesce(p_metadata,'{}'::jsonb),auth.uid(),auth.uid()
  )
  on conflict(id) do update set
    status=excluded.status,valid_until=excluded.valid_until,metadata=excluded.metadata,updated_by=auth.uid(),updated_at=now()
  where public.eva_client_relationships.empresa_id=p_empresa_id
  returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company relationship mutation denied' using errcode='42501'; end if;
  return jsonb_build_object('command',v_cmd->'command','relationship',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_entitlement_upsert(
  p_empresa_id uuid,p_product_id uuid,p_client_id uuid,p_entitlement_type text,p_status text default 'ACTIVE',
  p_remaining_uses integer default null,p_valid_until timestamptz default null,p_source_ref text default null,
  p_metadata jsonb default '{}'::jsonb,p_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_id uuid:=coalesce(p_id,gen_random_uuid()); v_cmd jsonb; v_row public.eva_clinic_entitlements;
begin
  if not private.eva_has_capability(p_empresa_id,'org.manage',auth.uid()) then
    raise exception 'Clinic entitlement management denied' using errcode='42501';
  end if;
  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.entitlement.upsert','clinic.entitlement',v_id,p_product_id,
    jsonb_build_object('id',v_id,'title','Entitlement '||p_entitlement_type,'status',p_status,'customerId',p_client_id,'metadata',coalesce(p_metadata,'{}'::jsonb)),
    'CLINIC_OPERATION',v_id::text,false
  );
  insert into public.eva_clinic_entitlements(
    id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref,metadata
  ) values (
    v_id,p_empresa_id,p_product_id,p_client_id,p_entitlement_type,p_status,p_remaining_uses,p_valid_until,p_source_ref,coalesce(p_metadata,'{}'::jsonb)
  )
  on conflict(id) do update set
    status=excluded.status,remaining_uses=excluded.remaining_uses,valid_until=excluded.valid_until,
    source_ref=excluded.source_ref,metadata=excluded.metadata,updated_at=now()
  where public.eva_clinic_entitlements.empresa_id=p_empresa_id
  returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company entitlement mutation denied' using errcode='42501'; end if;
  return jsonb_build_object('command',v_cmd->'command','entitlement',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_appointment_request(
  p_empresa_id uuid,
  p_product_id uuid,
  p_beneficiary_client_id uuid,
  p_specialty text,
  p_date date,
  p_time text,
  p_doctor text default null,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid(); v_responsible uuid; v_id uuid:=gen_random_uuid(); v_logical text; v_key text; v_cmd jsonb; v_row public.eva_clinic_appointment_requests;
begin
  if v_user is null or not private.eva_can_operate_beneficiary(p_empresa_id,p_product_id,p_beneficiary_client_id,v_user) then
    raise exception 'Beneficiary operation denied' using errcode='42501';
  end if;
  v_responsible:=coalesce(private.eva_current_client_id(p_empresa_id,v_user),p_beneficiary_client_id);
  v_logical:=md5(concat_ws('|',p_empresa_id,p_product_id,p_beneficiary_client_id,p_specialty,p_date,p_time,coalesce(p_doctor,'')));
  v_key:=coalesce(nullif(trim(p_idempotency_key),''),v_logical);

  select * into v_row from public.eva_clinic_appointment_requests
  where empresa_id=p_empresa_id and (logical_key=v_logical or idempotency_key=v_key);
  if found then return jsonb_build_object('request',to_jsonb(v_row),'replayed',true,'externalEffects',false); end if;

  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.appointment.request','clinic.appointment_request',v_id,p_product_id,
    jsonb_build_object(
      'id',v_id,'title','Solicitação de consulta','status','AWAITING_PROVIDER_RECHECK','customerId',p_beneficiary_client_id,
      'metadata',jsonb_build_object('specialty',p_specialty,'date',p_date,'time',p_time,'doctor',p_doctor,'providerRecheckRequired',true)
    ),
    'CLINIC_OPERATION',v_key,false
  );

  insert into public.eva_clinic_appointment_requests(
    id,empresa_id,product_id,beneficiary_client_id,responsible_client_id,requested_specialty,requested_date,
    requested_time,requested_doctor,logical_key,status,idempotency_key,created_by
  ) values (
    v_id,p_empresa_id,p_product_id,p_beneficiary_client_id,v_responsible,p_specialty,p_date,p_time,p_doctor,
    v_logical,'AWAITING_PROVIDER_RECHECK',v_key,v_user
  ) returning * into v_row;

  return jsonb_build_object(
    'command',v_cmd->'command','request',to_jsonb(v_row),
    'next','SERVER_PROVIDER_AVAILABILITY_RECHECK','externalEffects',false
  );
end;
$$;

create or replace function public.eva_client_health_snapshot(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid(); v_responsible uuid; v_beneficiary uuid; v_relationships jsonb; v_entitlements jsonb; v_requests jsonb; v_appointments jsonb;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  v_responsible:=private.eva_current_client_id(p_empresa_id,v_user);
  if private.eva_has_capability(p_empresa_id,'org.manage',v_user) and p_beneficiary_client_id is not null then
    v_beneficiary:=p_beneficiary_client_id;
  else
    if v_responsible is null then raise exception 'No CLIENT linked to authenticated user' using errcode='42501'; end if;
    v_beneficiary:=coalesce(p_beneficiary_client_id,v_responsible);
    if not private.eva_can_operate_beneficiary(p_empresa_id,p_product_id,v_beneficiary,v_user) then
      raise exception 'Beneficiary access denied' using errcode='42501';
    end if;
  end if;

  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at),'[]'::jsonb) into v_relationships
    from public.eva_client_relationships r
    where r.empresa_id=p_empresa_id and r.product_id=p_product_id
      and r.responsible_client_id=coalesce(v_responsible,v_beneficiary) and r.status='ACTIVE';
  select coalesce(jsonb_agg(to_jsonb(e) order by e.valid_until nulls last),'[]'::jsonb) into v_entitlements
    from public.eva_clinic_entitlements e
    where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=v_beneficiary;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc),'[]'::jsonb) into v_requests
    from (select * from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=v_beneficiary order by created_at desc limit 50) r;
  select coalesce(jsonb_agg(to_jsonb(a) order by a.start_time desc),'[]'::jsonb) into v_appointments
    from public.appointments a
    join public.eva_clinic_appointment_requests r on r.appointment_id=a.id
    where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.beneficiary_client_id=v_beneficiary;

  return jsonb_build_object(
    'snapshotClass','EVA_CLIENT_HEALTH','empresaId',p_empresa_id,'productId',p_product_id,
    'responsibleClientId',v_responsible,'beneficiaryClientId',v_beneficiary,
    'relationships',v_relationships,'entitlements',v_entitlements,'appointmentRequests',v_requests,'appointments',v_appointments,
    'clinicalDataBoundary','MINIMUM_OPERATIONAL_ONLY','externalEffects',false,'generatedAt',now()
  );
end;
$$;

-- RLS: no direct writes. Management and portal reads are capability/relationship gated.
do $$ declare t text; begin
  foreach t in array array[
    'eva_client_auth_links','eva_client_relationships','eva_clinic_entitlements','eva_clinic_provider_bindings','eva_clinic_appointment_requests'
  ] loop execute format('alter table public.%I enable row level security',t); end loop;
end $$;

revoke insert,update,delete on public.eva_client_auth_links from authenticated;
revoke insert,update,delete on public.eva_client_relationships from authenticated;
revoke insert,update,delete on public.eva_clinic_entitlements from authenticated;
revoke insert,update,delete on public.eva_clinic_provider_bindings from authenticated;
revoke insert,update,delete on public.eva_clinic_appointment_requests from authenticated;
grant select on public.eva_client_auth_links,public.eva_client_relationships,public.eva_clinic_entitlements,
  public.eva_clinic_provider_bindings,public.eva_clinic_appointment_requests to authenticated;

drop policy if exists eva_client_auth_links_read on public.eva_client_auth_links;
create policy eva_client_auth_links_read on public.eva_client_auth_links for select to authenticated using (
  user_id=auth.uid() or private.eva_has_capability(empresa_id,'org.manage',auth.uid())
);
drop policy if exists eva_client_relationships_read on public.eva_client_relationships;
create policy eva_client_relationships_read on public.eva_client_relationships for select to authenticated using (
  private.eva_has_capability(empresa_id,'org.manage',auth.uid())
  or responsible_client_id=private.eva_current_client_id(empresa_id,auth.uid())
);
drop policy if exists eva_clinic_entitlements_read on public.eva_clinic_entitlements;
create policy eva_clinic_entitlements_read on public.eva_clinic_entitlements for select to authenticated using (
  private.eva_has_capability(empresa_id,'org.manage',auth.uid())
  or private.eva_can_operate_beneficiary(empresa_id,product_id,client_id,auth.uid())
);
drop policy if exists eva_clinic_provider_bindings_read on public.eva_clinic_provider_bindings;
create policy eva_clinic_provider_bindings_read on public.eva_clinic_provider_bindings for select to authenticated using (
  private.eva_has_capability(empresa_id,'org.manage',auth.uid())
);
drop policy if exists eva_clinic_appointment_requests_read on public.eva_clinic_appointment_requests;
create policy eva_clinic_appointment_requests_read on public.eva_clinic_appointment_requests for select to authenticated using (
  private.eva_has_capability(empresa_id,'org.manage',auth.uid())
  or private.eva_can_operate_beneficiary(empresa_id,product_id,beneficiary_client_id,auth.uid())
);

revoke all on function public.eva_clinic_auth_link_upsert(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.eva_clinic_auth_link_upsert(uuid,uuid,uuid,text,text) to authenticated;
revoke all on function public.eva_clinic_relationship_upsert(uuid,uuid,uuid,uuid,text,text,timestamptz,jsonb,uuid) from public,anon;
grant execute on function public.eva_clinic_relationship_upsert(uuid,uuid,uuid,uuid,text,text,timestamptz,jsonb,uuid) to authenticated;
revoke all on function public.eva_clinic_entitlement_upsert(uuid,uuid,uuid,text,text,integer,timestamptz,text,jsonb,uuid) from public,anon;
grant execute on function public.eva_clinic_entitlement_upsert(uuid,uuid,uuid,text,text,integer,timestamptz,text,jsonb,uuid) to authenticated;
revoke all on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) from public,anon;
grant execute on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) to authenticated;
revoke all on function public.eva_client_health_snapshot(uuid,uuid,uuid) from public,anon;
grant execute on function public.eva_client_health_snapshot(uuid,uuid,uuid) to authenticated;

commit;
