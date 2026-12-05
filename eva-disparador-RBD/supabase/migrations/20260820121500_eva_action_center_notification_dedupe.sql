-- Action Center notifications are internal, actionable and deduplicated only
-- while open. Closed historical actions remain immutable evidence and a later
-- recurrence may create a new action with the same stable source key.
begin;

alter table public.eva_action_items
  add column if not exists dedupe_key text;

alter table public.eva_action_items
  drop constraint if exists eva_action_items_dedupe_key_nonblank;
alter table public.eva_action_items
  add constraint eva_action_items_dedupe_key_nonblank
  check (dedupe_key is null or length(trim(dedupe_key)) between 1 and 240);

create unique index if not exists eva_action_items_open_notification_dedupe_idx
  on public.eva_action_items(empresa_id, source_domain, source_type, dedupe_key)
  where dedupe_key is not null and status not in ('DONE', 'DISMISSED');

create or replace function public.eva_action_item_upsert(
  p_empresa_id uuid,
  p_title text,
  p_priority text default 'NORMAL',
  p_status text default 'OPEN',
  p_due_at timestamptz default null,
  p_owner_user_id uuid default null,
  p_source_domain text default 'WORK',
  p_source_type text default 'MANUAL',
  p_source_id uuid default null,
  p_metadata jsonb default '{}'::jsonb,
  p_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_id uuid:=coalesce(p_id,gen_random_uuid());
  v_source_domain text:=upper(trim(coalesce(p_source_domain,'')));
  v_source_type text:=upper(trim(coalesce(p_source_type,'')));
  v_dedupe_key text:=nullif(trim(coalesce(p_metadata->>'dedupeKey','')),'');
  v_row public.eva_action_items;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'org.read',v_user) then
    raise exception 'Action Center access denied' using errcode='42501';
  end if;
  if p_priority not in ('LOW','NORMAL','HIGH','CRITICAL') then raise exception 'Invalid action priority' using errcode='22023'; end if;
  if p_status not in ('OPEN','IN_PROGRESS','BLOCKED','DONE','DISMISSED') then raise exception 'Invalid action status' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_title,'')),'') is null then raise exception 'Action title required' using errcode='22023'; end if;
  if v_source_domain='' or v_source_type='' then raise exception 'Action source is required' using errcode='22023'; end if;
  if v_source_type='NOTIFICATION' and v_dedupe_key is null then
    raise exception 'Notification dedupe key required' using errcode='22023';
  end if;
  if p_owner_user_id is not null and p_owner_user_id<>v_user and not private.eva_has_capability(p_empresa_id,'org.manage',v_user) then
    raise exception 'Assigning another owner requires org.manage' using errcode='42501';
  end if;

  insert into public.eva_action_items(
    id,empresa_id,title,priority,status,due_at,owner_user_id,source_domain,source_type,source_id,dedupe_key,metadata,created_by,updated_by
  ) values(
    v_id,p_empresa_id,trim(p_title),p_priority,p_status,p_due_at,p_owner_user_id,v_source_domain,v_source_type,p_source_id,v_dedupe_key,
    coalesce(p_metadata,'{}'::jsonb),v_user,v_user
  )
  on conflict (empresa_id,source_domain,source_type,dedupe_key)
    where dedupe_key is not null and status not in ('DONE','DISMISSED')
  do update set
    title=excluded.title,priority=excluded.priority,status=excluded.status,due_at=excluded.due_at,
    owner_user_id=excluded.owner_user_id,source_id=excluded.source_id,metadata=excluded.metadata,
    updated_by=v_user,updated_at=now()
  where public.eva_action_items.empresa_id=p_empresa_id
  returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company action mutation denied' using errcode='42501'; end if;

  insert into public.eva_event_ledger(
    empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    p_empresa_id,'work.action_item',v_row.id,'work.action_item.updated','USER_REQUEST',
    jsonb_build_object(
      'priority',v_row.priority,'status',v_row.status,'ownerUserId',v_row.owner_user_id,
      'dedupeKey',v_row.dedupe_key,'externalEffects',false
    ),v_user
  );
  return jsonb_build_object('action',to_jsonb(v_row),'externalEffects',false);
end;
$$;

comment on column public.eva_action_items.dedupe_key is
  'Stable producer key for one currently-open internal notification per company/domain/type; never a provider or customer identifier.';

commit;
