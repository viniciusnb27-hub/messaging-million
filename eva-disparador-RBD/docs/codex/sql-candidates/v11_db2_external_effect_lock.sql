-- CANDIDATE COMPANION FOR DB2.
-- Exactly-once safety lock around external messaging effects.

create table if not exists private.eva_delivery_effect_locks (
  effect_type text not null,
  aggregate_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id),
  status text not null check(status in ('started','confirmed','rejected','unknown')),
  attempt_key uuid not null,
  provider_message_id text,
  safe_error text,
  started_at timestamptz not null default now(),
  resolved_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key(effect_type,aggregate_id)
);
create index if not exists eva_delivery_effect_locks_status_idx
  on private.eva_delivery_effect_locks(status,updated_at);

create or replace function public.eva_external_effect_begin(
  p_effect_type text,p_aggregate_id uuid,p_empresa_id uuid,p_attempt_key uuid
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v private.eva_delivery_effect_locks;
begin
  if p_attempt_key is null or p_aggregate_id is null or nullif(trim(coalesce(p_effect_type,'')),'') is null then raise exception 'Invalid effect lock' using errcode='22023'; end if;
  select * into v from private.eva_delivery_effect_locks where effect_type=p_effect_type and aggregate_id=p_aggregate_id for update;
  if not found then
    insert into private.eva_delivery_effect_locks(effect_type,aggregate_id,empresa_id,status,attempt_key)
    values(p_effect_type,p_aggregate_id,p_empresa_id,'started',p_attempt_key) returning * into v;
    return jsonb_build_object('allowed',true,'status',v.status,'attemptKey',v.attempt_key);
  end if;
  if v.empresa_id<>p_empresa_id then raise exception 'Cross-tenant effect lock' using errcode='42501'; end if;
  if v.status='rejected' then
    update private.eva_delivery_effect_locks
    set status='started',attempt_key=p_attempt_key,provider_message_id=null,safe_error=null,started_at=now(),resolved_at=null,updated_at=now()
    where effect_type=p_effect_type and aggregate_id=p_aggregate_id returning * into v;
    return jsonb_build_object('allowed',true,'status',v.status,'attemptKey',v.attempt_key);
  end if;
  return jsonb_build_object('allowed',false,'status',v.status,'attemptKey',v.attempt_key,'providerMessageId',v.provider_message_id,'safeError',v.safe_error,'startedAt',v.started_at);
end;
$$;

create or replace function public.eva_external_effect_finish(
  p_effect_type text,p_aggregate_id uuid,p_attempt_key uuid,p_status text,p_provider_message_id text default null,p_safe_error text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v private.eva_delivery_effect_locks;
begin
  if p_status not in ('confirmed','rejected','unknown') then raise exception 'Invalid effect outcome' using errcode='22023'; end if;
  update private.eva_delivery_effect_locks
  set status=p_status,provider_message_id=p_provider_message_id,safe_error=left(p_safe_error,500),resolved_at=now(),updated_at=now()
  where effect_type=p_effect_type and aggregate_id=p_aggregate_id and attempt_key=p_attempt_key and status='started'
  returning * into v;
  if not found then
    select * into v from private.eva_delivery_effect_locks where effect_type=p_effect_type and aggregate_id=p_aggregate_id;
    if not found then raise exception 'Effect lock missing' using errcode='22023'; end if;
  end if;
  return jsonb_build_object('status',v.status,'providerMessageId',v.provider_message_id,'safeError',v.safe_error,'attemptKey',v.attempt_key,'startedAt',v.started_at,'resolvedAt',v.resolved_at);
end;
$$;

create or replace function public.eva_external_effect_status(
  p_effect_type text,p_aggregate_id uuid,p_empresa_id uuid
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v private.eva_delivery_effect_locks;
begin
  select * into v from private.eva_delivery_effect_locks
  where effect_type=p_effect_type and aggregate_id=p_aggregate_id and empresa_id=p_empresa_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'status',v.status,'attemptKey',v.attempt_key,'providerMessageId',v.provider_message_id,
    'safeError',v.safe_error,'startedAt',v.started_at,'resolvedAt',v.resolved_at,'updatedAt',v.updated_at
  );
end;
$$;

revoke all on function public.eva_external_effect_begin(text,uuid,uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_external_effect_finish(text,uuid,uuid,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_external_effect_status(text,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_external_effect_begin(text,uuid,uuid,uuid) to service_role;
grant execute on function public.eva_external_effect_finish(text,uuid,uuid,text,text,text) to service_role;
grant execute on function public.eva_external_effect_status(text,uuid,uuid) to service_role;
