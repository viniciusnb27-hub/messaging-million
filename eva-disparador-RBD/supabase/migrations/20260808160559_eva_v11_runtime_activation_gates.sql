-- EVA V11 release hardening — schema-on / behavior-off runtime gates.
-- These gates are independent from UI feature flags and default to OFF by absence.
-- They prevent automatic financial/commission triggers from changing production
-- behavior immediately after schema installation.

create table if not exists private.eva_v11_runtime_activation_gates (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  gate_key text not null check (gate_key in ('finance_posting','sales_commission')),
  enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  reason text not null,
  primary key (empresa_id,gate_key)
);

create table if not exists private.eva_v11_runtime_activation_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  gate_key text not null,
  previous_enabled boolean not null,
  new_enabled boolean not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_role text not null,
  reason text not null,
  created_at timestamptz not null default now()
);

create index if not exists eva_v11_runtime_activation_audit_lookup_idx
  on private.eva_v11_runtime_activation_audit(empresa_id,gate_key,created_at desc);

create or replace function private.eva_v11_runtime_gate_enabled(p_empresa_id uuid,p_gate_key text)
returns boolean
language sql
stable
security definer
set search_path=pg_catalog,private
as $$
  select case
    when p_gate_key not in ('finance_posting','sales_commission') then false
    else coalesce((
      select g.enabled
      from private.eva_v11_runtime_activation_gates g
      where g.empresa_id=p_empresa_id and g.gate_key=p_gate_key
    ),false)
  end;
$$;

create or replace function public.eva_admin_set_runtime_gate(
  p_empresa_id uuid,p_gate_key text,p_enabled boolean,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_role text:=coalesce(auth.role(),'');
  v_user uuid:=auth.uid();
  v_previous boolean:=false;
begin
  if v_role<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_gate_key not in ('finance_posting','sales_commission') then raise exception 'Runtime gate invalido' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  if not exists(select 1 from public.crm_empresas e where e.id=p_empresa_id and e.active) then raise exception 'Operacao invalida' using errcode='22023'; end if;

  select coalesce(g.enabled,false) into v_previous
  from private.eva_v11_runtime_activation_gates g
  where g.empresa_id=p_empresa_id and g.gate_key=p_gate_key;
  if not found then v_previous:=false; end if;

  insert into private.eva_v11_runtime_activation_gates(empresa_id,gate_key,enabled,updated_by,reason,updated_at)
  values(p_empresa_id,p_gate_key,p_enabled,v_user,trim(p_reason),now())
  on conflict(empresa_id,gate_key) do update
    set enabled=excluded.enabled,updated_by=excluded.updated_by,reason=excluded.reason,updated_at=now();

  insert into private.eva_v11_runtime_activation_audit(
    empresa_id,gate_key,previous_enabled,new_enabled,actor_user_id,actor_role,reason
  ) values(p_empresa_id,p_gate_key,v_previous,p_enabled,v_user,v_role,trim(p_reason));

  return jsonb_build_object(
    'empresaId',p_empresa_id,'gateKey',p_gate_key,'previousEnabled',v_previous,
    'enabled',p_enabled,'reason',trim(p_reason),'updatedAt',now()
  );
end;
$$;

create or replace function public.eva_admin_runtime_gate_status(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_role text:=coalesce(auth.role(),''); v_rows jsonb;
begin
  if v_role<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if not exists(select 1 from public.crm_empresas e where e.id=p_empresa_id and e.active) then raise exception 'Operacao invalida' using errcode='22023'; end if;
  select jsonb_object_agg(k.gate_key,coalesce(g.enabled,false)) into v_rows
  from (values ('finance_posting'),('sales_commission')) k(gate_key)
  left join private.eva_v11_runtime_activation_gates g
    on g.empresa_id=p_empresa_id and g.gate_key=k.gate_key;
  return jsonb_build_object('empresaId',p_empresa_id,'gates',coalesce(v_rows,'{}'::jsonb));
end;
$$;

revoke all on function private.eva_v11_runtime_gate_enabled(uuid,text) from public,anon,authenticated,service_role;
revoke all on function public.eva_admin_set_runtime_gate(uuid,text,boolean,text) from public,anon,authenticated;
revoke all on function public.eva_admin_runtime_gate_status(uuid) from public,anon,authenticated;
grant execute on function public.eva_admin_set_runtime_gate(uuid,text,boolean,text) to service_role;
grant execute on function public.eva_admin_runtime_gate_status(uuid) to service_role;
