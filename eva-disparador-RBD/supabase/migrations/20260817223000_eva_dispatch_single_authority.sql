-- One active dispatch consumer per tenant/channel. Forward-only and behavior-off by default.
create table if not exists private.eva_dispatch_authority_registry (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  channel text not null,
  consumer_key text not null,
  state text not null default 'disabled',
  generation bigint not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_dispatch_authority_channel_check check (channel in ('whatsapp', 'email', 'agent_reply', 'distribution')),
  constraint eva_dispatch_authority_state_check check (state in ('disabled', 'shadow', 'fake', 'real')),
  constraint eva_dispatch_authority_consumer_key_check check (length(btrim(consumer_key)) between 1 and 120),
  constraint eva_dispatch_authority_generation_check check (generation > 0),
  constraint eva_dispatch_authority_consumer_unique unique (empresa_id, channel, consumer_key)
);

create unique index if not exists eva_dispatch_one_active_authority_per_channel_idx
  on private.eva_dispatch_authority_registry (empresa_id, channel)
  where state <> 'disabled';

revoke all on table private.eva_dispatch_authority_registry from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_dispatch_authority_registry to service_role;

create or replace function public.eva_dispatch_assert_authority(
  p_empresa_id uuid,
  p_channel text,
  p_consumer_key text,
  p_generation bigint
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_role text := coalesce(auth.jwt() ->> 'role', '');
  v_count integer;
begin
  if v_role <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;

  select count(*)::integer
    into v_count
  from private.eva_dispatch_authority_registry r
  where r.empresa_id = p_empresa_id
    and r.channel = p_channel
    and r.consumer_key = p_consumer_key
    and r.generation = p_generation
    and r.state <> 'disabled';

  if v_count <> 1 then
    raise exception using errcode = '55000', message = 'eva_dispatch_authority_fence_rejected';
  end if;
end;
$$;

create or replace function public.eva_dispatch_authority_readiness(
  p_empresa_id uuid,
  p_channel text
)
returns jsonb
language plpgsql
security definer
stable
set search_path = pg_catalog, public, private
as $$
declare
  v_role text := coalesce(auth.jwt() ->> 'role', '');
  v_count integer;
  v_state text;
  v_generation bigint;
begin
  if v_role <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;

  select count(*)::integer, max(r.state), max(r.generation)
    into v_count, v_state, v_generation
  from private.eva_dispatch_authority_registry r
  where r.empresa_id = p_empresa_id
    and r.channel = p_channel
    and r.state <> 'disabled';

  return jsonb_build_object(
    'activeAuthorityCount', v_count,
    'singleAuthority', v_count = 1,
    'state', case when v_count = 1 then v_state else 'disabled' end,
    'generationConfigured', v_count = 1 and v_generation is not null,
    'realDispatchAuthorized', false
  );
end;
$$;

revoke all on function public.eva_dispatch_assert_authority(uuid, text, text, bigint) from public, anon, authenticated;
revoke all on function public.eva_dispatch_authority_readiness(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_dispatch_assert_authority(uuid, text, text, bigint) to service_role;
grant execute on function public.eva_dispatch_authority_readiness(uuid, text) to service_role;

comment on table private.eva_dispatch_authority_registry is
  'Fail-closed registry: at most one non-disabled dispatch consumer per tenant/channel.';
comment on function public.eva_dispatch_assert_authority(uuid, text, text, bigint) is
  'Service-only generation fence. Does not enable dispatch or call a provider.';
