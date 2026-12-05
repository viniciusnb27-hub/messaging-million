-- GestorFlow (schema gestor) ligado ao registro central de clientes da EVA.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
-- Registro central: 20261021001000_eva_product_registry (private.eva_product_tenants).
--
-- Cada empresa cliente do GestorFlow (Celomar, Luto...) é uma instância do produto
-- GESTORFLOW (ou CRUZEIRO_LIFE, no caso da Luto) no registro (external_kind =
-- 'gestor_organization', external_ref = id da
-- organização). Depois de ligada, a empresa só funciona enquanto a instância estiver
-- pilot/active e ligada e o produto dela estiver ligado no registro: suspender ou
-- desligar no C-Level corta o acesso dos membros na hora (a regra entra nas três funções
-- de vínculo que as policies e os comandos usam). O suporte Yatta continua pela sessão de
-- suporte auditada do próprio gestor.
--
-- Organização ainda não ligada segue como antes (sem o controle do C-Level); a ligação é
-- feita pelo servidor com gestor.command_link_registry_tenant.

begin;

alter table gestor.organizations
  add column if not exists registry_tenant_id uuid unique
    references private.eva_product_tenants(id) on delete restrict;

comment on column gestor.organizations.registry_tenant_id is
  'Instância GESTORFLOW ou CRUZEIRO_LIFE no registro central (private.eva_product_tenants). Null = ainda não ligada.';

-- SECURITY DEFINER: as policies rodam como authenticated, que não tem USAGE em private.
-- Só lê o registro; devolve false para organização desconhecida.
create or replace function gestor_private.registry_tenant_open(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case
      when o.registry_tenant_id is null then true
      -- "Abre" é a regra única do registro (status, liga/desliga e interruptor do produto).
      else private.eva_product_tenant_is_open(o.registry_tenant_id)
    end
    from gestor.organizations o
    where o.id = target_organization_id
  ), false);
$$;

-- Chamada só de dentro das funções de vínculo (que rodam como dono); ninguém chama direto.
revoke all on function gestor_private.registry_tenant_open(uuid) from public, anon, authenticated;
grant execute on function gestor_private.registry_tenant_open(uuid) to service_role;

-- As três funções de vínculo (mesmo corpo de 20261023144007 / 20261023144321) passam a
-- exigir a instância aberta no registro.
create or replace function gestor_private.is_active_member(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = gestor, auth, extensions
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    where m.organization_id = target_organization_id
      and m.profile_id = auth.uid()
      and m.status = 'ACTIVE'
  ) and gestor_private.registry_tenant_open(target_organization_id);
$$;

create or replace function gestor_private.has_permission(
  target_organization_id uuid,
  permission_code text
)
returns boolean
language sql
stable
security definer
set search_path = gestor, auth, extensions
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.role_permissions rp on rp.role_id = mr.role_id
    join gestor.permissions p on p.id = rp.permission_id
    where m.organization_id = target_organization_id
      and m.profile_id = auth.uid()
      and m.status = 'ACTIVE'
      and p.code = permission_code
  ) and gestor_private.registry_tenant_open(target_organization_id);
$$;

create or replace function gestor_private.has_any_permission(
  target_organization_id uuid,
  permission_codes text[]
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select target_organization_id is not null and exists (
    select 1
    from gestor.organization_memberships m
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.role_permissions rp on rp.role_id = mr.role_id
    join gestor.permissions p on p.id = rp.permission_id
    where m.organization_id = target_organization_id
      and m.profile_id = auth.uid()
      and m.status = 'ACTIVE'
      and p.code::text = any(permission_codes)
  ) and gestor_private.registry_tenant_open(target_organization_id);
$$;

-- Liga uma organização do gestor à sua instância no registro. Só o servidor (service_role).
-- input: {organizationId, registryTenantId}
create or replace function gestor.command_link_registry_tenant(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_organization_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_tenant_id uuid := nullif(input->>'registryTenantId', '')::uuid;
  v_tenant private.eva_product_tenants;
  v_current uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role required' using errcode = '42501';
  end if;
  if v_organization_id is null or v_tenant_id is null then
    raise exception 'organizationId and registryTenantId are required' using errcode = '22023';
  end if;

  select o.registry_tenant_id into v_current
  from gestor.organizations o
  where o.id = v_organization_id
  for update;
  if not found then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;

  select t.* into v_tenant from private.eva_product_tenants t where t.id = v_tenant_id;
  if v_tenant.id is null then
    raise exception 'registry tenant not found' using errcode = 'P0002';
  end if;
  if not exists (select 1 from public.eva_products p where p.id = v_tenant.product_id and p.code in ('GESTORFLOW', 'CRUZEIRO_LIFE')) then
    raise exception 'registry tenant is not a GESTORFLOW or CRUZEIRO_LIFE instance' using errcode = '22023';
  end if;
  if v_tenant.external_kind is distinct from 'gestor_organization'
     or v_tenant.external_ref is distinct from v_organization_id::text then
    raise exception 'registry tenant does not point to this organization' using errcode = '22023';
  end if;
  if v_current is not null and v_current <> v_tenant_id then
    raise exception 'organization already linked to another registry tenant' using errcode = '23505';
  end if;

  update gestor.organizations
  set registry_tenant_id = v_tenant_id,
      updated_at = timezone('utc', now())
  where id = v_organization_id;

  return jsonb_build_object(
    'organizationId', v_organization_id,
    'registryTenantId', v_tenant_id,
    'open', gestor_private.registry_tenant_open(v_organization_id)
  );
end;
$$;

revoke all on function gestor.command_link_registry_tenant(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_link_registry_tenant(jsonb) to service_role;

commit;
