begin;

-- UNRELEASED draft corrected locally under AIQFOME_BACKEND_NIGHTLY_20260907.
-- Private public-source observations only. No CRM or outbound write path.
create table private.aiqfome_catalog_runs (
  id uuid primary key default gen_random_uuid(),
  status text not null check (status in ('RUNNING','SUCCEEDED','FAILED','BLOCKED')),
  source_directory_url text not null check (source_directory_url ~ '^https://aiqfome[.]com(/cidades)?/?$'),
  started_at timestamptz not null default now(), finished_at timestamptz,
  cities_discovered integer not null default 0 check (cities_discovered >= 0),
  stores_observed integer not null default 0 check (stores_observed >= 0), failure_code text,
  external_effects boolean not null default false check (not external_effects),
  check (isfinite(started_at)),
  check ((status='RUNNING' and finished_at is null) or
    (status<>'RUNNING' and finished_at is not null and isfinite(finished_at) and finished_at>=started_at))
);
create table private.aiqfome_catalog_cities (
  id uuid primary key default gen_random_uuid(),
  source_key text not null unique check (source_key ~ '^[a-z0-9][a-z0-9-]{0,119}$'),
  display_name text not null check (char_length(btrim(display_name)) between 1 and 180),
  source_url text not null unique check (source_url ~ '^https://aiqfome[.]com/(cidade/[a-z0-9-]+|restaurantes/[a-z0-9-]+-[A-Z]{2})$'),
  first_observed_at timestamptz not null, last_observed_at timestamptz not null,
  last_run_id uuid references private.aiqfome_catalog_runs(id) on delete restrict,
  check (isfinite(first_observed_at) and isfinite(last_observed_at) and last_observed_at>=first_observed_at)
);
create table private.aiqfome_catalog_stores (
  id uuid primary key default gen_random_uuid(),
  city_id uuid not null references private.aiqfome_catalog_cities(id) on delete restrict,
  source_store_id text not null check (source_store_id ~ '^[1-9][0-9]{0,119}$'),
  display_name text not null check (char_length(btrim(display_name)) between 1 and 280),
  source_url text not null unique check (source_url ~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'),
  first_observed_at timestamptz not null, last_observed_at timestamptz not null,
  last_run_id uuid references private.aiqfome_catalog_runs(id) on delete restrict,
  unique(city_id,source_store_id),
  check (isfinite(first_observed_at) and isfinite(last_observed_at) and last_observed_at>=first_observed_at)
);
create table private.aiqfome_catalog_status_observations (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references private.aiqfome_catalog_runs(id) on delete restrict,
  store_id uuid not null references private.aiqfome_catalog_stores(id) on delete restrict,
  source_status text not null check (source_status in ('OPEN','CLOSED','UNKNOWN')),
  raw_status text check (char_length(raw_status)<=500),
  source_url text not null check (source_url ~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'),
  html_sha256 text check (html_sha256 ~ '^[a-f0-9]{64}$'),
  observed_at timestamptz not null check (isfinite(observed_at)),
  captured_at timestamptz not null default now(),
  external_effects boolean not null default false check (not external_effects),
  unique(store_id,observed_at)
);
create table private.aiqfome_catalog_ingest_receipts (
  receipt_id uuid primary key, payload_hash text not null,
  response jsonb not null, created_at timestamptz not null default now()
);
create index aiqfome_catalog_cities_last_observed_idx on private.aiqfome_catalog_cities(last_observed_at desc);
create index aiqfome_catalog_stores_city_idx on private.aiqfome_catalog_stores(city_id,last_observed_at desc);
create index aiqfome_catalog_status_store_observed_idx on private.aiqfome_catalog_status_observations(store_id,observed_at,id);
alter table private.aiqfome_catalog_runs enable row level security;
alter table private.aiqfome_catalog_cities enable row level security;
alter table private.aiqfome_catalog_stores enable row level security;
alter table private.aiqfome_catalog_status_observations enable row level security;
alter table private.aiqfome_catalog_ingest_receipts enable row level security;
revoke all on private.aiqfome_catalog_runs,private.aiqfome_catalog_cities,private.aiqfome_catalog_stores,
  private.aiqfome_catalog_status_observations,private.aiqfome_catalog_ingest_receipts from public,anon,authenticated,service_role;

create function private.aiqfome_immutable_ledger() returns trigger
language plpgsql set search_path=pg_catalog as $$
begin raise exception 'Aiqfome ledger is immutable' using errcode='55000'; end; $$;
revoke all on function private.aiqfome_immutable_ledger() from public,anon,authenticated,service_role;
create trigger aiqfome_observation_immutable before update or delete or truncate
  on private.aiqfome_catalog_status_observations for each statement execute function private.aiqfome_immutable_ledger();
create trigger aiqfome_receipt_immutable before update or delete or truncate
  on private.aiqfome_catalog_ingest_receipts for each statement execute function private.aiqfome_immutable_ledger();

create function private.aiqfome_store_identity(p_key text,p_city_url text,p_url text) returns boolean
language sql immutable set search_path=pg_catalog as $$
  select coalesce(p_url ~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'
    and p_key in (split_part(p_url,'/',5),split_part(p_url,'/',5)||'-'||lower(split_part(p_url,'/',4)))
    and p_city_url in ('https://aiqfome.com/cidade/'||p_key,
      'https://aiqfome.com/restaurantes/'||split_part(p_url,'/',5)||'-'||split_part(p_url,'/',4))
    and split_part(p_url,'/',4) in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA','PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'),false);
$$;
revoke all on function private.aiqfome_store_identity(text,text,text) from public,anon,authenticated,service_role;

create function public.eva_aiqfome_catalog_write(p_operation text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,private as $$
declare
  v_id uuid; v_run uuid; v_store uuid; v_city uuid; v_time timestamptz; v_count integer:=0;
  v_row record; v_item jsonb; v_response jsonb; v_hash text; v_receipt uuid;
  v_observation private.aiqfome_catalog_status_observations%rowtype;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'Aiqfome catalog write requires service role' using errcode='42501'; end if;
  if jsonb_typeof(p_payload) is distinct from 'object' or p_operation is null then
    raise exception 'Invalid Aiqfome catalog request' using errcode='22023'; end if;
  if p_operation='ingest_observations' then
    if jsonb_typeof(p_payload->'observations') is distinct from 'array'
      or coalesce(jsonb_array_length(p_payload->'observations'),0) not between 1 and 20
      or coalesce(p_payload->>'receipt_id','') !~ '^[a-fA-F0-9-]{36}$'
      or coalesce(p_payload->>'cycle_date','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or (p_payload - array['receipt_id','cycle_date','observations']) <> '{}'::jsonb then
      raise exception 'Invalid ingest envelope' using errcode='22023'; end if;
    perform (p_payload->>'cycle_date')::date;
    v_receipt:=(p_payload->>'receipt_id')::uuid;
    v_hash:=encode(sha256(convert_to(p_payload::text,'utf8')),'hex');
    perform pg_advisory_xact_lock(hashtextextended('aiqfome:receipt:'||v_receipt::text,0));
    select * into v_row from private.aiqfome_catalog_ingest_receipts where receipt_id=v_receipt;
    if found then
      if v_row.payload_hash<>v_hash then raise exception 'Ingest receipt payload conflict' using errcode='22023'; end if;
      return v_row.response;
    end if;
    v_response:=public.eva_aiqfome_catalog_write('open_run',jsonb_build_object('source_directory_url','https://aiqfome.com/cidades','started_at',now()));
    v_run:=(v_response->>'id')::uuid;
    -- Consistent lock order for batches sharing cities/stores.
    for v_item in select value from jsonb_array_elements(p_payload->'observations')
      order by value->'city'->>'source_key',value->>'source_store_id',value->>'observed_at'
    loop
      if jsonb_typeof(v_item) is distinct from 'object' or jsonb_typeof(v_item->'city') is distinct from 'object'
        or coalesce(v_item->>'html_sha256','') !~ '^[a-f0-9]{64}$'
        or (v_item-array['city','source_store_id','display_name','source_url','source_status','observed_at','html_sha256','raw_status'])<>'{}'::jsonb
        or ((v_item->'city')-array['source_key','display_name','source_url'])<>'{}'::jsonb then
        raise exception 'Invalid ingest observation' using errcode='22023'; end if;
      if exists(select 1 from unnest(array['source_store_id','display_name','source_url','source_status','observed_at','html_sha256']) as k
        where jsonb_typeof(v_item->k) is distinct from 'string')
        or exists(select 1 from unnest(array['source_key','display_name','source_url']) as k where jsonb_typeof(v_item->'city'->k) is distinct from 'string')
        or (v_item ? 'raw_status' and jsonb_typeof(v_item->'raw_status') not in ('string','null')) then
        raise exception 'Invalid ingest field types' using errcode='22023'; end if;
      v_response:=public.eva_aiqfome_catalog_write('upsert_city',(v_item->'city')||jsonb_build_object('run_id',v_run,'observed_at',v_item->>'observed_at'));
      v_city:=(v_response->>'id')::uuid;
      v_response:=public.eva_aiqfome_catalog_write('upsert_store',(v_item-'city')||jsonb_build_object('city_id',v_city,'run_id',v_run));
      v_store:=(v_response->>'id')::uuid;
      v_response:=public.eva_aiqfome_catalog_write('record_observation',(v_item-'city')||jsonb_build_object('store_id',v_store,'run_id',v_run));
      v_count:=v_count+(v_response->>'appended')::integer;
    end loop;
    perform public.eva_aiqfome_catalog_write('finish_run',jsonb_build_object('run_id',v_run,'status','SUCCEEDED','finished_at',clock_timestamp(),'stores_observed',v_count,'cities_discovered',(select count(distinct value->'city'->>'source_key') from jsonb_array_elements(p_payload->'observations'))));
    v_response:=jsonb_build_object('accepted',true,'receipt_id',v_receipt,'appended',v_count,'run_id',v_run);
    insert into private.aiqfome_catalog_ingest_receipts values(v_receipt,v_hash,v_response,now());
    return v_response;
  elsif p_operation='open_run' then
    insert into private.aiqfome_catalog_runs(status,source_directory_url,started_at)
      values('RUNNING',p_payload->>'source_directory_url',(p_payload->>'started_at')::timestamptz) returning id into v_id;
    return jsonb_build_object('id',v_id);
  end if;
  v_run:=(p_payload->>'run_id')::uuid;
  perform 1 from private.aiqfome_catalog_runs where id=v_run and status='RUNNING' for update;
  if not found then raise exception 'Aiqfome run is not open' using errcode='P0002'; end if;
  if p_operation in ('upsert_city','upsert_store','record_observation') then
    if jsonb_typeof(p_payload->'observed_at') is distinct from 'string' or
      (p_payload->>'observed_at') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$' then
      raise exception 'Invalid observation time' using errcode='22023'; end if;
    v_time:=(p_payload->>'observed_at')::timestamptz;
    if v_time is null or not isfinite(v_time) or v_time>clock_timestamp()+interval '5 minutes' then
      raise exception 'Invalid observation time' using errcode='22023'; end if;
  end if;
  if p_operation='upsert_city' then
    if not coalesce(p_payload->>'source_url'='https://aiqfome.com/cidade/'||(p_payload->>'source_key') or
      ((p_payload->>'source_url') ~ '^https://aiqfome[.]com/restaurantes/[a-z0-9-]+-[A-Z]{2}$' and
      p_payload->>'source_key' in (lower(split_part(p_payload->>'source_url','/',5)),regexp_replace(lower(split_part(p_payload->>'source_url','/',5)),'-[a-z]{2}$',''))),false) then
      raise exception 'City source identity mismatch' using errcode='22023'; end if;
    insert into private.aiqfome_catalog_cities(source_key,display_name,source_url,first_observed_at,last_observed_at,last_run_id)
      values(p_payload->>'source_key',p_payload->>'display_name',p_payload->>'source_url',v_time,v_time,v_run)
      on conflict(source_key) do nothing returning id into v_id;
    select * into v_row from private.aiqfome_catalog_cities where source_key=p_payload->>'source_key' for update;
    if v_row.source_url is distinct from p_payload->>'source_url' then raise exception 'City source identity conflict' using errcode='22023'; end if;
    update private.aiqfome_catalog_cities set first_observed_at=least(first_observed_at,v_time),
      display_name=case when v_time>last_observed_at then p_payload->>'display_name' else display_name end,
      last_run_id=case when v_time>last_observed_at then v_run else last_run_id end,last_observed_at=greatest(last_observed_at,v_time)
      where id=v_row.id;
    return jsonb_build_object('id',v_row.id);
  elsif p_operation='upsert_store' then
    v_city:=(p_payload->>'city_id')::uuid;
    select * into v_row from private.aiqfome_catalog_cities where id=v_city;
    if not found or not private.aiqfome_store_identity(v_row.source_key,v_row.source_url,p_payload->>'source_url') then
      raise exception 'Store city identity mismatch' using errcode='22023'; end if;
    insert into private.aiqfome_catalog_stores(city_id,source_store_id,display_name,source_url,first_observed_at,last_observed_at,last_run_id)
      values(v_city,p_payload->>'source_store_id',p_payload->>'display_name',p_payload->>'source_url',v_time,v_time,v_run)
      on conflict(city_id,source_store_id) do nothing;
    select * into v_row from private.aiqfome_catalog_stores where city_id=v_city and source_store_id=p_payload->>'source_store_id' for update;
    if v_row.source_url is distinct from p_payload->>'source_url' then raise exception 'Store source identity conflict' using errcode='22023'; end if;
    update private.aiqfome_catalog_stores set first_observed_at=least(first_observed_at,v_time),
      display_name=case when v_time>last_observed_at then p_payload->>'display_name' else display_name end,
      last_run_id=case when v_time>last_observed_at then v_run else last_run_id end,last_observed_at=greatest(last_observed_at,v_time) where id=v_row.id;
    return jsonb_build_object('id',v_row.id);
  elsif p_operation='record_observation' then
    select * into v_row from private.aiqfome_catalog_stores where id=(p_payload->>'store_id')::uuid for update;
    if not found or v_row.source_url is distinct from p_payload->>'source_url' then raise exception 'Observation source identity mismatch' using errcode='22023'; end if;
    insert into private.aiqfome_catalog_status_observations(run_id,store_id,source_status,raw_status,source_url,html_sha256,observed_at)
      values(v_run,v_row.id,p_payload->>'source_status',nullif(p_payload->>'raw_status',''),p_payload->>'source_url',p_payload->>'html_sha256',v_time)
      on conflict(store_id,observed_at) do nothing returning id into v_id;
    if v_id is null then
      select * into v_observation from private.aiqfome_catalog_status_observations where store_id=v_row.id and observed_at=v_time;
      if v_observation.source_status is distinct from p_payload->>'source_status'
        or v_observation.raw_status is distinct from nullif(p_payload->>'raw_status','')
        or v_observation.html_sha256 is distinct from p_payload->>'html_sha256' then
        raise exception 'Observation identity content conflict' using errcode='22023'; end if;
      return jsonb_build_object('id',v_observation.id,'appended',0);
    end if;
    return jsonb_build_object('id',v_id,'appended',1);
  elsif p_operation='finish_run' then
    if coalesce(p_payload->>'status','') not in ('SUCCEEDED','FAILED','BLOCKED') then raise exception 'Invalid terminal status' using errcode='22023'; end if;
    update private.aiqfome_catalog_runs set status=p_payload->>'status',finished_at=(p_payload->>'finished_at')::timestamptz,
      cities_discovered=coalesce((p_payload->>'cities_discovered')::integer,0),stores_observed=coalesce((p_payload->>'stores_observed')::integer,0),failure_code=nullif(p_payload->>'failure_code','') where id=v_run;
    return jsonb_build_object('id',v_run);
  end if;
  raise exception 'Unsupported Aiqfome catalog operation' using errcode='22023';
end; $$;
revoke all on function public.eva_aiqfome_catalog_write(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_aiqfome_catalog_write(text,jsonb) to service_role;
commit;
