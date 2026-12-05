begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create table if not exists public.crm_communication_threads (
  id uuid primary key default uuid_generate_v4(),
  kind text not null default 'direct' check (kind in ('direct','group')),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  last_message_at timestamptz,
  archived_at timestamptz
);

create table if not exists public.crm_communication_participants (
  thread_id uuid not null references public.crm_communication_threads(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  last_read_at timestamptz,
  primary key (thread_id, user_id)
);

create table if not exists public.crm_communication_messages (
  id uuid primary key default uuid_generate_v4(),
  thread_id uuid not null references public.crm_communication_threads(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 4000),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '2 years')
);

create table if not exists public.crm_communication_presence (
  user_id uuid primary key references auth.users(id) on delete cascade,
  status text not null default 'offline' check (status in ('online','away','offline')),
  last_seen_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists crm_communication_participants_user_idx
  on public.crm_communication_participants(user_id, thread_id);
create index if not exists crm_communication_messages_thread_idx
  on public.crm_communication_messages(thread_id, created_at);
create index if not exists crm_communication_messages_expiry_idx
  on public.crm_communication_messages(expires_at);
create index if not exists crm_communication_presence_status_idx
  on public.crm_communication_presence(status, last_seen_at);

alter table public.crm_communication_threads enable row level security;
alter table public.crm_communication_participants enable row level security;
alter table public.crm_communication_messages enable row level security;
alter table public.crm_communication_presence enable row level security;

revoke all on table public.crm_communication_threads,
  public.crm_communication_participants,
  public.crm_communication_messages,
  public.crm_communication_presence from public, anon, authenticated;

create or replace function private.crm_communication_can_see_user(p_target_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  with me as (
    select
      (select auth.uid()) as user_id,
      private.crm_can_view_all_accounts() as is_management,
      exists (
        select 1 from public.commercial_teams team
        where team.active and team.franchise_user_id = (select auth.uid())
      ) as is_franchisee,
      (
        exists (
          select 1 from public.crm_empresa_members member
          where member.user_id = (select auth.uid())
            and member.active and member.role in ('admin','operator')
        )
        or exists (
          select 1 from public.commercial_teams team
          where team.active and team.franchise_user_id is null
            and (team.supervisor_user_id = (select auth.uid())
              or team.manager_user_id = (select auth.uid()))
        )
      ) as is_internal,
      (
        exists (
          select 1 from public.commercial_team_members member
          where member.seller_user_id = (select auth.uid()) and member.active
        )
        or exists (
          select 1 from public.crm_empresa_members member
          where member.user_id = (select auth.uid())
            and member.active and member.role = 'seller'
        )
      ) as has_partner_link
  ),
  target_scope as (
    select
      exists (
        select 1
        from public.profiles profile
        join private.crm_platform_viewers viewer
          on viewer.central_user_id = profile.central_user_id and viewer.active
        where profile.id = p_target_user_id and profile.active
      ) as is_management,
      exists (
        select 1
        from public.commercial_teams team
        where team.active and team.franchise_user_id = (select user_id from me)
          and (
            p_target_user_id = team.supervisor_user_id
            or p_target_user_id = team.franchise_user_id
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = p_target_user_id and member.active
            )
          )
      ) as is_own_franchise_team,
      exists (
        select 1
        from public.commercial_teams team
        where team.active and team.franchise_user_id is null
          and (
            team.supervisor_user_id = (select user_id from me)
            or team.manager_user_id = (select user_id from me)
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = (select user_id from me) and member.active
            )
          )
          and (
            p_target_user_id = team.supervisor_user_id
            or p_target_user_id = team.manager_user_id
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = p_target_user_id and member.active
            )
          )
      ) as is_shared_internal_team,
      exists (
        select 1
        from public.commercial_teams team
        where team.active
          and (
            exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = (select user_id from me) and member.active
            )
            or exists (
              select 1 from public.crm_empresa_members company_member
              where company_member.user_id = (select user_id from me)
                and company_member.empresa_id = team.empresa_id
                and company_member.active
                and company_member.role in ('admin','operator','seller')
            )
          )
          and team.supervisor_user_id = p_target_user_id
      ) as is_own_supervisor
  )
  select
    p_target_user_id = (select user_id from me)
    or (select is_management from me)
    or (
      (select is_franchisee from me)
      and ((select is_management from target_scope) or (select is_own_franchise_team from target_scope))
    )
    or (
      (select is_internal from me)
      and ((select is_management from target_scope) or (select is_shared_internal_team from target_scope))
    )
    or (
      (select has_partner_link from me)
      and not (select is_internal from me)
      and not (select is_franchisee from me)
      and (select is_own_supervisor from target_scope)
    );
$$;

create or replace function private.crm_communication_role_label(p_target_user_id uuid)
returns text
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select case
    when exists (
      select 1 from public.profiles profile
      join private.crm_platform_viewers viewer
        on viewer.central_user_id = profile.central_user_id and viewer.active
      where profile.id = p_target_user_id and profile.active
    ) then 'Gestão Yatta'
    when exists (
      select 1 from public.commercial_teams team
      where team.active and team.franchise_user_id = p_target_user_id
    ) then 'Franqueado'
    when exists (
      select 1 from public.commercial_teams team
      where team.active and team.supervisor_user_id = p_target_user_id
    ) or exists (
      select 1 from public.user_roles role_row
      where role_row.user_id = p_target_user_id
        and role_row.role = 'supervisor'::public.app_role
    ) then 'Supervisor'
    when exists (
      select 1 from public.commercial_team_members member
      where member.seller_user_id = p_target_user_id and member.active
    ) or exists (
      select 1 from public.user_roles role_row
      where role_row.user_id = p_target_user_id
        and role_row.role = 'seller'::public.app_role
    ) then 'Vendedor'
    when exists (
      select 1 from public.crm_empresa_members member
      where member.user_id = p_target_user_id and member.active and member.role = 'operator'
    ) then 'Operação'
    when exists (
      select 1 from public.crm_empresa_members member
      where member.user_id = p_target_user_id and member.active and member.role = 'admin'
    ) then 'Administrador parceiro'
    else 'Colaborador'
  end;
$$;

create or replace function public.crm_communication_heartbeat(p_status text default 'online')
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_status not in ('online','away','offline') then raise exception 'status invalido'; end if;
  delete from public.crm_communication_messages where expires_at <= now();
  insert into public.crm_communication_presence(user_id,status,last_seen_at,updated_at)
  values ((select auth.uid()), p_status, now(), now())
  on conflict (user_id) do update set status=excluded.status,last_seen_at=excluded.last_seen_at,updated_at=excluded.updated_at;
  return jsonb_build_object('status',p_status,'last_seen_at',now());
end;
$$;

create or replace function public.crm_communication_directory()
returns table (user_id uuid, first_name text, role_label text, status text, last_seen_at timestamptz, is_self boolean)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select
    profile.id,
    split_part(trim(coalesce(nullif(profile.name,''), nullif(profile.email,''), 'Colaborador')), ' ', 1) as first_name,
    private.crm_communication_role_label(profile.id),
    case
      when presence.status = 'online' and presence.last_seen_at >= now() - interval '90 seconds' then 'online'
      when presence.status = 'away' and presence.last_seen_at >= now() - interval '5 minutes' then 'away'
      else 'offline'
    end,
    presence.last_seen_at,
    profile.id = (select auth.uid())
  from public.profiles profile
  left join public.crm_communication_presence presence on presence.user_id = profile.id
  where profile.active and private.crm_communication_can_see_user(profile.id)
  order by
    case
      when presence.status = 'online' and presence.last_seen_at >= now() - interval '90 seconds' then 0
      when presence.status = 'away' and presence.last_seen_at >= now() - interval '5 minutes' then 1
      else 2
    end,
    2;
$$;

create or replace function public.crm_communication_start_direct(p_target_user_id uuid)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare current_user_id uuid := (select auth.uid()); direct_thread_id uuid;
begin
  if current_user_id is null or p_target_user_id is null or current_user_id = p_target_user_id then raise exception 'destinatario invalido'; end if;
  if not private.crm_communication_can_see_user(p_target_user_id) then raise exception 'destinatario nao autorizado'; end if;
  select participant.thread_id into direct_thread_id
  from public.crm_communication_participants participant
  join public.crm_communication_participants other on other.thread_id=participant.thread_id and other.user_id=p_target_user_id
  join public.crm_communication_threads thread on thread.id=participant.thread_id and thread.kind='direct' and thread.archived_at is null
  where participant.user_id=current_user_id limit 1;
  if direct_thread_id is null then
    insert into public.crm_communication_threads(created_by) values(current_user_id) returning id into direct_thread_id;
    insert into public.crm_communication_participants(thread_id,user_id)
    values(direct_thread_id,current_user_id),(direct_thread_id,p_target_user_id);
  end if;
  return direct_thread_id;
end;
$$;

create or replace function public.crm_communication_threads()
returns table (thread_id uuid, peer_user_id uuid, peer_first_name text, peer_role_label text, peer_status text, last_message text, last_message_at timestamptz, unread_count integer)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select
    thread.id,
    peer.id,
    split_part(trim(coalesce(nullif(peer.name,''), nullif(peer.email,''), 'Colaborador')), ' ', 1),
    private.crm_communication_role_label(peer.id),
    case
      when presence.status = 'online' and presence.last_seen_at >= now() - interval '90 seconds' then 'online'
      when presence.status = 'away' and presence.last_seen_at >= now() - interval '5 minutes' then 'away'
      else 'offline'
    end,
    latest.body,
    latest.created_at,
    coalesce(unread.total,0)::integer
  from public.crm_communication_threads thread
  join public.crm_communication_participants mine on mine.thread_id=thread.id and mine.user_id=(select auth.uid())
  join public.crm_communication_participants peer_participant on peer_participant.thread_id=thread.id and peer_participant.user_id<>(select auth.uid())
  join public.profiles peer on peer.id=peer_participant.user_id and peer.active
  left join public.crm_communication_presence presence on presence.user_id=peer.id
  left join lateral (
    select message.body,message.created_at
    from public.crm_communication_messages message
    where message.thread_id=thread.id and message.expires_at>now()
    order by message.created_at desc limit 1
  ) latest on true
  left join lateral (
    select count(*)::integer as total
    from public.crm_communication_messages message
    where message.thread_id=thread.id and message.sender_id<>(select auth.uid())
      and message.expires_at>now() and message.created_at>coalesce(mine.last_read_at,'epoch'::timestamptz)
  ) unread on true
  where thread.kind='direct' and thread.archived_at is null and private.crm_communication_can_see_user(peer.id)
  order by coalesce(thread.last_message_at,thread.created_at) desc;
$$;

create or replace function public.crm_communication_messages(p_thread_id uuid)
returns table (message_id uuid, sender_id uuid, sender_first_name text, sender_role_label text, body text, created_at timestamptz, expires_at timestamptz)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select
    message.id,message.sender_id,
    split_part(trim(coalesce(nullif(profile.name,''), nullif(profile.email,''), 'Colaborador')), ' ', 1),
    private.crm_communication_role_label(message.sender_id),
    message.body,message.created_at,message.expires_at
  from public.crm_communication_messages message
  join public.crm_communication_participants participant on participant.thread_id=message.thread_id and participant.user_id=(select auth.uid())
  join public.profiles profile on profile.id=message.sender_id
  where message.thread_id=p_thread_id and message.expires_at>now()
  order by message.created_at;
$$;

create or replace function public.crm_communication_send_message(p_thread_id uuid,p_body text)
returns table (message_id uuid,sender_id uuid,sender_first_name text,sender_role_label text,body text,created_at timestamptz,expires_at timestamptz)
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare inserted public.crm_communication_messages;
begin
  if not exists (select 1 from public.crm_communication_participants participant where participant.thread_id=p_thread_id and participant.user_id=(select auth.uid())) then raise exception 'conversa nao autorizada'; end if;
  if char_length(btrim(coalesce(p_body,'')))<1 or char_length(p_body)>4000 then raise exception 'mensagem invalida'; end if;
  delete from public.crm_communication_messages where expires_at<=now();
  insert into public.crm_communication_messages(thread_id,sender_id,body,expires_at)
  values(p_thread_id,(select auth.uid()),btrim(p_body),now()+interval '2 years') returning * into inserted;
  update public.crm_communication_threads set last_message_at=inserted.created_at where id=p_thread_id;
  return query
    select inserted.id,inserted.sender_id,
      split_part(trim(coalesce(nullif(profile.name,''),nullif(profile.email,''),'Colaborador')), ' ', 1),
      private.crm_communication_role_label(inserted.sender_id),inserted.body,inserted.created_at,inserted.expires_at
    from public.profiles profile where profile.id=inserted.sender_id;
end;
$$;

create or replace function public.crm_communication_mark_read(p_thread_id uuid)
returns void language sql security definer
set search_path = pg_catalog, public, private
as $$
  update public.crm_communication_participants set last_read_at=now()
  where thread_id=p_thread_id and user_id=(select auth.uid());
$$;

revoke all on function public.crm_communication_heartbeat(text) from public, anon;
revoke all on function public.crm_communication_directory() from public, anon;
revoke all on function public.crm_communication_start_direct(uuid) from public, anon;
revoke all on function public.crm_communication_threads() from public, anon;
revoke all on function public.crm_communication_messages(uuid) from public, anon;
revoke all on function public.crm_communication_send_message(uuid,text) from public, anon;
revoke all on function public.crm_communication_mark_read(uuid) from public, anon;
grant execute on function public.crm_communication_heartbeat(text) to authenticated;
grant execute on function public.crm_communication_directory() to authenticated;
grant execute on function public.crm_communication_start_direct(uuid) to authenticated;
grant execute on function public.crm_communication_threads() to authenticated;
grant execute on function public.crm_communication_messages(uuid) to authenticated;
grant execute on function public.crm_communication_send_message(uuid,text) to authenticated;
grant execute on function public.crm_communication_mark_read(uuid) to authenticated;

commit;
