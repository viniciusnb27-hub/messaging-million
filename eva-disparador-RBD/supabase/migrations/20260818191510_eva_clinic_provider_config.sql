-- Product-level ClinicProvider configuration. Credentials remain in the existing secret boundary.
-- This table stores routing/config metadata only; no secret values and no provider call.
begin;

create table if not exists public.eva_clinic_product_config (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  provider_key text not null default 'MOBIMEDICAL',
  default_agent_id uuid references public.agents(id) on delete set null,
  base_url text,
  enabled boolean not null default false,
  effect_mode text not null default 'OFF' check (effect_mode in ('OFF','SHADOW','ACTIVE')),
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,product_id,provider_key)
);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('clinic.config.upsert','CLINIC','PROVIDER_CONFIG','UPSERT_RECORD','org.manage','CRITICAL',true,false)
on conflict(command_type) do update set
  required_capability=excluded.required_capability,
  risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,
  external_effect=excluded.external_effect,
  active=true;

create or replace function public.eva_clinic_product_config_upsert(
  p_empresa_id uuid,
  p_product_id uuid,
  p_provider_key text,
  p_default_agent_id uuid,
  p_base_url text,
  p_enabled boolean,
  p_effect_mode text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  v_id uuid:=gen_random_uuid();
  v_row public.eva_clinic_product_config;
  v_existing public.eva_clinic_product_config;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'org.manage',v_user) then
    raise exception 'Clinic configuration access denied' using errcode='42501';
  end if;
  if not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level approval required for ClinicProvider configuration' using errcode='42501';
  end if;
  if p_effect_mode not in ('OFF','SHADOW','ACTIVE') then
    raise exception 'Invalid ClinicProvider effect mode' using errcode='22023';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Reason required' using errcode='22023';
  end if;
  if p_default_agent_id is not null and not exists(
    select 1 from public.agents a where a.id=p_default_agent_id
  ) then raise exception 'Compatibility agent not found' using errcode='22023'; end if;

  select * into v_existing from public.eva_clinic_product_config
    where empresa_id=p_empresa_id and product_id=p_product_id
      and provider_key=coalesce(nullif(trim(p_provider_key),''),'MOBIMEDICAL');

  if found then v_id:=v_existing.id; end if;

  insert into public.eva_clinic_product_config(
    id,empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,
    created_by,updated_by
  ) values (
    v_id,p_empresa_id,p_product_id,coalesce(nullif(trim(p_provider_key),''),'MOBIMEDICAL'),
    p_default_agent_id,nullif(trim(p_base_url),''),p_enabled,p_effect_mode,v_user,v_user
  )
  on conflict(empresa_id,product_id,provider_key) do update set
    default_agent_id=excluded.default_agent_id,
    base_url=excluded.base_url,
    enabled=excluded.enabled,
    effect_mode=excluded.effect_mode,
    updated_by=v_user,
    updated_at=now()
  returning * into v_row;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    p_empresa_id,p_product_id,'clinic.provider_config',v_row.id,'clinic.provider_config.updated',
    'CLEVEL_DECISION',
    jsonb_build_object(
      'providerKey',v_row.provider_key,
      'enabled',v_row.enabled,
      'effectMode',v_row.effect_mode,
      'compatibilityAgentConfigured',v_row.default_agent_id is not null,
      'baseUrlConfigured',v_row.base_url is not null,
      'reason',left(p_reason,500),
      'externalEffects',false
    ),v_user
  );

  return jsonb_build_object('config',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_authorized_request(p_request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  r public.eva_clinic_appointment_requests;
  c public.eva_clinic_product_config;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
  if not found then raise exception 'Appointment request not found' using errcode='22023'; end if;
  if not private.eva_can_operate_beneficiary(r.empresa_id,r.product_id,r.beneficiary_client_id,v_user)
     and not private.eva_has_capability(r.empresa_id,'org.manage',v_user) then
    raise exception 'Appointment request access denied' using errcode='42501';
  end if;
  select * into c from public.eva_clinic_product_config
    where empresa_id=r.empresa_id and product_id=r.product_id and provider_key=r.provider_key;
  return jsonb_build_object(
    'request',to_jsonb(r),
    'provider',case when c.id is null then null else jsonb_build_object(
      'providerKey',c.provider_key,
      'enabled',c.enabled,
      'effectMode',c.effect_mode,
      'configured',c.default_agent_id is not null and c.base_url is not null,
      'defaultAgentId',c.default_agent_id,
      'baseUrl',c.base_url
    ) end,
    'externalEffects',false
  );
end;
$$;

alter table public.eva_clinic_product_config enable row level security;
revoke insert,update,delete on public.eva_clinic_product_config from authenticated;
grant select on public.eva_clinic_product_config to authenticated;
drop policy if exists eva_clinic_product_config_read on public.eva_clinic_product_config;
create policy eva_clinic_product_config_read on public.eva_clinic_product_config
  for select to authenticated using (
    private.eva_has_capability(empresa_id,'org.manage',auth.uid())
    or (enabled and private.eva_is_member(empresa_id,auth.uid()))
  );

revoke all on function public.eva_clinic_product_config_upsert(uuid,uuid,text,uuid,text,boolean,text,text) from public,anon;
grant execute on function public.eva_clinic_product_config_upsert(uuid,uuid,text,uuid,text,boolean,text,text) to authenticated;
revoke all on function public.eva_clinic_authorized_request(uuid) from public,anon;
grant execute on function public.eva_clinic_authorized_request(uuid) to authenticated;

commit;
