begin;
-- UNRELEASED draft corrected locally; no write path to the existing source base.
create table private.aiqfome_base_references (
  id uuid primary key default gen_random_uuid(),
  base_key text not null check (base_key=btrim(base_key) and char_length(base_key) between 2 and 100),
  record_ref text not null check (record_ref=btrim(record_ref) and char_length(record_ref) between 1 and 320),
  base_revision text not null check (base_revision=btrim(base_revision) and char_length(base_revision) between 1 and 180),
  city_source_key text not null check (city_source_key ~ '^[a-z0-9][a-z0-9-]{0,119}$'),
  source_store_id text not null check (source_store_id ~ '^[1-9][0-9]{0,119}$'),
  source_url text not null check (source_url ~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'),
  status text not null default 'CONFIRMED' check (status in ('CONFIRMED','REVIEW_REQUIRED')),
  provenance jsonb not null default '{}'::jsonb check (jsonb_typeof(provenance)='object'),
  external_effects boolean not null default false check (not external_effects),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(), unique(base_key,record_ref)
);
create unique index aiqfome_base_references_confirmed_source_idx on private.aiqfome_base_references(city_source_key,source_store_id) where status='CONFIRMED';
create table private.aiqfome_base_reference_revisions (
  id uuid primary key default gen_random_uuid(),
  base_reference_id uuid not null references private.aiqfome_base_references(id) on delete restrict,
  base_revision text not null check (base_revision=btrim(base_revision) and char_length(base_revision) between 1 and 180),
  provenance jsonb not null check (jsonb_typeof(provenance)='object'),
  created_at timestamptz not null default now(), unique(base_reference_id,base_revision)
);
create table private.aiqfome_enrichment_versions (
  id uuid primary key default gen_random_uuid(),
  base_reference_id uuid not null references private.aiqfome_base_references(id) on delete restrict,
  observation_id uuid not null references private.aiqfome_catalog_status_observations(id) on delete restrict,
  observed_at timestamptz not null,attributes jsonb not null check (jsonb_typeof(attributes)='object'),
  source_hash text not null check (source_hash ~ '^[a-f0-9]{64}$'),
  external_effects boolean not null default false check (not external_effects),
  created_at timestamptz not null default now(),unique(base_reference_id,observation_id)
);
create index aiqfome_enrichment_versions_reference_idx on private.aiqfome_enrichment_versions(base_reference_id,observed_at desc);
create table private.aiqfome_enrichment_review_queue (
  id uuid primary key default gen_random_uuid(),base_key text not null,record_ref text not null,
  city_source_key text not null,source_store_id text not null,
  reason text not null check (reason in ('source_identity_conflict','source_url_mismatch','source_not_cataloged','revision_provenance_conflict')),
  state text not null default 'OPEN' check (state in ('OPEN','RESOLVED')),
  external_effects boolean not null default false check (not external_effects),
  created_at timestamptz not null default now(),resolved_at timestamptz,
  unique(base_key,record_ref,city_source_key,source_store_id,reason,state)
);
alter table private.aiqfome_base_references enable row level security;
alter table private.aiqfome_base_reference_revisions enable row level security;
alter table private.aiqfome_enrichment_versions enable row level security;
alter table private.aiqfome_enrichment_review_queue enable row level security;
revoke all on private.aiqfome_base_references,private.aiqfome_base_reference_revisions,private.aiqfome_enrichment_versions,private.aiqfome_enrichment_review_queue from public,anon,authenticated,service_role;
create trigger aiqfome_reference_immutable before update or delete or truncate on private.aiqfome_base_references for each statement execute function private.aiqfome_immutable_ledger();
create trigger aiqfome_revision_immutable before update or delete or truncate on private.aiqfome_base_reference_revisions for each statement execute function private.aiqfome_immutable_ledger();
create trigger aiqfome_version_immutable before update or delete or truncate on private.aiqfome_enrichment_versions for each statement execute function private.aiqfome_immutable_ledger();

create function private.aiqfome_append_enrichment(p_observation_id uuid) returns integer
language plpgsql security definer set search_path=pg_catalog,private as $$
declare v_count integer;
begin
  insert into private.aiqfome_enrichment_versions(base_reference_id,observation_id,observed_at,attributes,source_hash)
    select ref.id,obs.id,obs.observed_at,
      jsonb_build_object('kind','aiqfome_store_observation_v1','provider','AIQFOME','citySourceKey',city.source_key,
        'sourceStoreId',store.source_store_id,'sourceUrl',obs.source_url,'sourceStatus',obs.source_status,
        'rawStatus',obs.raw_status,'htmlSha256',obs.html_sha256,
        'observedAt',to_char(obs.observed_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')),
      encode(sha256(convert_to(jsonb_build_array(obs.id,obs.source_status,obs.raw_status,obs.source_url,
        obs.html_sha256,extract(epoch from obs.observed_at))::text,'utf8')),'hex')
    from private.aiqfome_catalog_status_observations obs
    join private.aiqfome_catalog_stores store on store.id=obs.store_id
    join private.aiqfome_catalog_cities city on city.id=store.city_id
    join private.aiqfome_base_references ref on ref.city_source_key=city.source_key and ref.source_store_id=store.source_store_id
      and ref.source_url=obs.source_url and ref.status='CONFIRMED'
    where obs.id=p_observation_id on conflict(base_reference_id,observation_id) do nothing;
  get diagnostics v_count=row_count; return v_count;
end; $$;
revoke all on function private.aiqfome_append_enrichment(uuid) from public,anon,authenticated,service_role;
create function private.aiqfome_catalog_observation_enrichment_trigger() returns trigger
language plpgsql security definer set search_path=pg_catalog,private as $$
begin perform private.aiqfome_append_enrichment(new.id); return new; end; $$;
revoke all on function private.aiqfome_catalog_observation_enrichment_trigger() from public,anon,authenticated,service_role;
create trigger aiqfome_catalog_observation_enrichment after insert on private.aiqfome_catalog_status_observations for each row execute function private.aiqfome_catalog_observation_enrichment_trigger();

create function public.eva_aiqfome_base_enrichment_write(p_operation text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog,private as $$
declare
  v_store uuid;v_ref private.aiqfome_base_references%rowtype;v_reason text;v_count integer:=0;
  v_limit integer:=100;v_cursor_time timestamptz;v_cursor_id uuid;v_next jsonb;v_more boolean:=false;
  v_row record;v_seen integer:=0;v_provenance jsonb;
begin
  if (select auth.role()) is distinct from 'service_role' then raise exception 'Aiqfome base enrichment requires service role' using errcode='42501'; end if;
  if jsonb_typeof(p_payload) is distinct from 'object' or p_operation is distinct from 'upsert_base_reference'
    or (p_payload-array['base_key','record_ref','base_revision','city_source_key','source_store_id','source_url','provenance','limit','cursor'])<>'{}'::jsonb then
    raise exception 'Invalid Aiqfome base enrichment request' using errcode='22023'; end if;
  if exists(select 1 from unnest(array['base_key','record_ref','base_revision','city_source_key','source_store_id','source_url']) as k
    where jsonb_typeof(p_payload->k) is distinct from 'string') then raise exception 'Invalid base field types' using errcode='22023'; end if;
  if coalesce(char_length(btrim(p_payload->>'base_key')),0) not between 2 and 100
    or coalesce(char_length(btrim(p_payload->>'record_ref')),0) not between 1 and 320
    or coalesce(char_length(btrim(p_payload->>'base_revision')),0) not between 1 and 180
    or (p_payload->>'base_key')<>btrim(p_payload->>'base_key') or (p_payload->>'record_ref')<>btrim(p_payload->>'record_ref')
    or (p_payload->>'base_revision')<>btrim(p_payload->>'base_revision')
    or coalesce(p_payload->>'city_source_key','') !~ '^[a-z0-9][a-z0-9-]{0,119}$'
    or coalesce(p_payload->>'source_store_id','') !~ '^[1-9][0-9]{0,119}$'
    or coalesce(p_payload->>'source_url','') !~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'
    or coalesce(p_payload->>'base_key','') ~ '[[:cntrl:]]' or coalesce(p_payload->>'record_ref','') ~ '[[:cntrl:]]'
    or coalesce(p_payload->>'base_revision','') ~ '[[:cntrl:]]' then
    raise exception 'Invalid base source identity' using errcode='22023'; end if;
  v_provenance:=coalesce(p_payload->'provenance','{}'::jsonb);
  if jsonb_typeof(v_provenance) is distinct from 'object' then raise exception 'Invalid provenance' using errcode='22023'; end if;
  if p_payload ? 'limit' then
    if jsonb_typeof(p_payload->'limit') is distinct from 'number' or (p_payload->>'limit') !~ '^[0-9]+$' then raise exception 'Invalid page limit' using errcode='22023'; end if;
    v_limit:=(p_payload->>'limit')::integer;
  end if;
  if v_limit not between 1 and 100 then raise exception 'Invalid page limit' using errcode='22023'; end if;
  if p_payload ? 'cursor' then
    if jsonb_typeof(p_payload->'cursor') is distinct from 'object' or ((p_payload->'cursor')-array['observed_at','id'])<>'{}'::jsonb then raise exception 'Invalid history cursor' using errcode='22023'; end if;
    v_cursor_time:=(p_payload->'cursor'->>'observed_at')::timestamptz;v_cursor_id:=(p_payload->'cursor'->>'id')::uuid;
    if v_cursor_time is null or not isfinite(v_cursor_time) or v_cursor_id is null then raise exception 'Invalid history cursor' using errcode='22023'; end if;
  end if;
  -- Shared with record_observation: registration and the observation trigger cannot miss each other.
  select store.id into v_store from private.aiqfome_catalog_stores store join private.aiqfome_catalog_cities city on city.id=store.city_id
    where city.source_key=p_payload->>'city_source_key' and store.source_store_id=p_payload->>'source_store_id' and store.source_url=p_payload->>'source_url' for update of store;
  if v_store is null then v_reason:='source_not_cataloged';
  else
    if v_cursor_id is not null and not exists(select 1 from private.aiqfome_catalog_status_observations where id=v_cursor_id and store_id=v_store and observed_at=v_cursor_time) then raise exception 'History cursor does not belong to source' using errcode='22023'; end if;
    insert into private.aiqfome_base_references(base_key,record_ref,base_revision,city_source_key,source_store_id,source_url,provenance)
      values(p_payload->>'base_key',p_payload->>'record_ref',p_payload->>'base_revision',p_payload->>'city_source_key',p_payload->>'source_store_id',p_payload->>'source_url',v_provenance) on conflict do nothing;
    select * into v_ref from private.aiqfome_base_references where base_key=p_payload->>'base_key' and record_ref=p_payload->>'record_ref';
    if v_ref.id is null then v_reason:='source_identity_conflict';
    elsif v_ref.city_source_key is distinct from p_payload->>'city_source_key' or v_ref.source_store_id is distinct from p_payload->>'source_store_id'
      or v_ref.source_url is distinct from p_payload->>'source_url' or v_ref.status<>'CONFIRMED' then v_reason:='source_url_mismatch';
    else
      insert into private.aiqfome_base_reference_revisions(base_reference_id,base_revision,provenance) values(v_ref.id,p_payload->>'base_revision',v_provenance) on conflict do nothing;
      if exists(select 1 from private.aiqfome_base_reference_revisions where base_reference_id=v_ref.id and base_revision=p_payload->>'base_revision' and provenance<>v_provenance) then v_reason:='revision_provenance_conflict'; end if;
    end if;
  end if;
  if v_reason is not null then
    insert into private.aiqfome_enrichment_review_queue(base_key,record_ref,city_source_key,source_store_id,reason) values(p_payload->>'base_key',p_payload->>'record_ref',p_payload->>'city_source_key',p_payload->>'source_store_id',v_reason) on conflict do nothing;
    return jsonb_build_object('outcome',case when v_reason='source_not_cataloged' then 'NO_MATCH' else 'REVIEW_REQUIRED' end,'reason',v_reason,'appended',0,'has_more',false,'next_cursor',null);
  end if;
  for v_row in select id,observed_at from private.aiqfome_catalog_status_observations where store_id=v_store
    and (observed_at,id)>(coalesce(v_cursor_time,'-infinity'::timestamptz),coalesce(v_cursor_id,'00000000-0000-0000-0000-000000000000'::uuid))
    order by observed_at,id limit v_limit+1
  loop
    v_seen:=v_seen+1;if v_seen>v_limit then v_more:=true;exit;end if;
    v_count:=v_count+private.aiqfome_append_enrichment(v_row.id);
    v_next:=jsonb_build_object('observed_at',to_char(v_row.observed_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),'id',v_row.id);
  end loop;
  return jsonb_build_object('outcome','APPEND_ENRICHMENT_VERSION','reference_id',v_ref.id,'appended',v_count,'has_more',v_more,'next_cursor',case when v_more then v_next else null end);
end; $$;
revoke all on function public.eva_aiqfome_base_enrichment_write(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_aiqfome_base_enrichment_write(text,jsonb) to service_role;
commit;
