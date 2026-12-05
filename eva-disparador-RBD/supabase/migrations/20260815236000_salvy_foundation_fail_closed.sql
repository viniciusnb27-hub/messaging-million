-- Salvy foundation only: tenant state, audit and fake-health readiness.
-- This migration intentionally cannot enable a provider client, worker, send
-- path or network request. A later, separately authorized release is required
-- for any real provider interaction.

create table if not exists private.eva_salvy_tenant_controls (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  state text not null default 'disabled'
    check (state in ('disabled', 'fake_ready')),
  fake_health_enabled boolean not null default true,
  provider_client_enabled boolean not null default false
    check (provider_client_enabled = false),
  kill_switch_engaged boolean not null default true
    check (kill_switch_engaged),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_reason text not null default 'Salvy foundation initialized'
);

create table if not exists private.eva_salvy_foundation_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  event_type text not null check (event_type in ('fake_health_recorded', 'control_initialized')),
  result text not null check (result in ('healthy', 'degraded', 'unavailable')),
  detail_code text not null check (detail_code ~ '^[a-z0-9_]{1,64}$'),
  actor_role text not null check (actor_role in ('service_role', 'migration')),
  created_at timestamptz not null default now()
);

create index if not exists eva_salvy_foundation_audit_empresa_created_idx
  on private.eva_salvy_foundation_audit (empresa_id, created_at desc);

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.salvy_foundation',
  false,
  '{"providerNetworkAllowed":false,"killSwitchEngaged":true}'::jsonb
)
on conflict (flag_key) do nothing;

revoke all on table private.eva_salvy_tenant_controls from public, anon, authenticated;
revoke all on table private.eva_salvy_foundation_audit from public, anon, authenticated;

create or replace function public.eva_salvy_foundation_status(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_control private.eva_salvy_tenant_controls;
  v_effect_mode text := 'disabled';
  v_feature_enabled boolean := false;
begin
  if v_user is null or not exists (
    select 1
      from public.crm_empresa_members membership
      join public.crm_empresas empresa on empresa.id = membership.empresa_id
     where membership.empresa_id = p_empresa_id
       and membership.user_id = v_user
       and membership.active
       and empresa.active
  ) then
    raise exception 'Salvy foundation access denied' using errcode = '42501';
  end if;

  select * into v_control
    from private.eva_salvy_tenant_controls
   where empresa_id = p_empresa_id;

  select mode into v_effect_mode
    from private.eva_external_effect_controls
   where effect = 'salvy';

  select coalesce(override.enabled, defaults.enabled)
    into v_feature_enabled
    from private.eva_feature_flag_defaults defaults
    left join private.eva_feature_flag_overrides override
      on override.flag_key = defaults.flag_key
     and override.empresa_id = p_empresa_id
   where defaults.flag_key = 'eva.salvy_foundation';

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'state', coalesce(v_control.state, 'disabled'),
    'featureFlagEnabled', coalesce(v_feature_enabled, false),
    'fakeHealthEnabled', coalesce(v_control.fake_health_enabled, true),
    'providerClientEnabled', false,
    'killSwitchEngaged', true,
    'providerNetworkAllowed', false,
    'externalEffectMode', coalesce(v_effect_mode, 'disabled')
  );
end;
$$;

create or replace function public.eva_salvy_record_fake_health(
  p_empresa_id uuid,
  p_result text,
  p_detail_code text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_audit_id uuid;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Salvy fake health recorder requires service role' using errcode = '42501';
  end if;

  if p_result not in ('healthy', 'degraded', 'unavailable')
     or p_detail_code !~ '^[a-z0-9_]{1,64}$' then
    raise exception 'Invalid redacted fake health result' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.crm_empresas empresa
     where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception 'Unknown active company' using errcode = '22023';
  end if;

  insert into private.eva_salvy_foundation_audit (
    empresa_id, event_type, result, detail_code, actor_role
  ) values (
    p_empresa_id, 'fake_health_recorded', p_result, p_detail_code, 'service_role'
  ) returning id into v_audit_id;

  return v_audit_id;
end;
$$;

revoke all on function public.eva_salvy_foundation_status(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.eva_salvy_record_fake_health(uuid, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_salvy_foundation_status(uuid) to authenticated;
grant execute on function public.eva_salvy_record_fake_health(uuid, text, text) to service_role;
