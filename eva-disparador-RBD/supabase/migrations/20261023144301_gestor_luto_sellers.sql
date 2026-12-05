-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180020_luto_sellers.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- L6: cadastro real de vendedores (Equipe comercial).
--
-- Antes desta migration:
--   * nenhum comando gravava vendedor: a tela Equipe comercial só funcionava na
--     demonstração e o cadastro de cliente (que exige vendedor ativo) travava;
--   * qualquer membro ativo, inclusive o vendedor, podia inserir e alterar
--     sellers, seller_teams e employees direto pela API (políticas
--     *_member_insert/_member_update de 202609190008), e seller_team_members
--     aceitava escrita de quem tem sales.write (o papel SELLER tem).
--
-- A partir daqui:
--   * comandos no banco (SECURITY DEFINER, chamados pela tela via RPC) para
--     criar, editar, suspender/reativar/desligar, trocar supervisor,
--     transferir carteira e ligar o vendedor a uma conta de acesso;
--   * só gerencia a equipe quem tem admin.full (administrador), team.write
--     (gestor comercial) ou o service_role; vendedor não;
--   * escrita direta em sellers, seller_teams, seller_team_members e employees
--     fica fechada para anon/authenticated (leitura por membro continua);
--   * trocar o vendedor responsável de um cliente (customer_accounts.owner_seller_id)
--     exige a mesma permissão;
--   * toda ação dos comandos grava em audit_logs (source SALES_TEAM).
--
-- Nada é apagado: vendedor sai por suspensão (SUSPENDED) ou desligamento
-- (INACTIVE). Histórico de vendas e comissões (orders.seller_id,
-- commission_entries) nunca é alterado pela transferência de carteira.
-- Nenhuma regra de veículos (Celomar) é tocada: o tenant sem o módulo
-- "sellers" não ganha papel novo, e as tabelas alteradas não são usadas pelo
-- perfil de veículos.
begin;

-- ---------------------------------------------------------------------------
-- 1. Permissão e papel "Gestor comercial"
-- ---------------------------------------------------------------------------
insert into gestor.permissions (code, description) values
  ('team.write', 'Gerenciar vendedores, supervisores e carteiras')
on conflict (code) do update set description = excluded.description;

-- Cria (ou completa) o papel SALES_MANAGER da organização. As permissões são
-- uma sugestão inicial: o cliente ainda não respondeu quem pode o quê.
create or replace function gestor_private.apply_sales_team_roles(target_organization_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role_id uuid;
begin
  if target_organization_id is null then
    return null;
  end if;

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (
    target_organization_id,
    'SALES_MANAGER',
    'Gestor comercial',
    'Cadastra e gerencia vendedores, supervisores e carteiras. Permissões iniciais sugeridas; confirmar com o cliente.',
    true
  )
  on conflict (organization_id, code) do update set is_system = true
  returning id into v_role_id;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_role_id, p.id
  from gestor.permissions p
  where p.code::text in (
    'team.write',
    'customers.read',
    'customers.write',
    'sales.read',
    'sales.write',
    'contracts.read',
    'commission.read'
  )
  on conflict do nothing;

  return v_role_id;
end;
$$;

-- Tenant que recebe o módulo "sellers" ganha o papel automaticamente, também
-- no provisionamento futuro (gestor_private.provision_yatta_tenant grava as entitlements).
create or replace function gestor_private.sales_team_on_module_entitlement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.enabled and lower(new.module_code::text) = 'sellers' then
    perform gestor_private.apply_sales_team_roles(new.organization_id);
  end if;
  return new;
end;
$$;

drop trigger if exists tenant_module_entitlements_sales_team_roles on gestor.tenant_module_entitlements;
create trigger tenant_module_entitlements_sales_team_roles
after insert or update of enabled, module_code on gestor.tenant_module_entitlements
for each row execute function gestor_private.sales_team_on_module_entitlement();

do $$
declare
  v_org record;
begin
  for v_org in
    select distinct e.organization_id
    from gestor.tenant_module_entitlements e
    where e.enabled and lower(e.module_code::text) = 'sellers'
  loop
    perform gestor_private.apply_sales_team_roles(v_org.organization_id);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Estrutura: função na equipe, supervisor e vínculos dentro da organização
-- ---------------------------------------------------------------------------
alter table gestor.sellers
  add column if not exists team_role text not null default 'SELLER',
  add column if not exists supervisor_seller_id uuid,
  add column if not exists status_changed_at timestamptz,
  add column if not exists created_by uuid references gestor.profiles(id),
  add column if not exists updated_by uuid references gestor.profiles(id);

alter table gestor.sellers
  add constraint sellers_team_role_check check (team_role in ('SELLER', 'SUPERVISOR'));
-- Supervisor não tem supervisor: impede ciclo e mantém a hierarquia em dois níveis.
alter table gestor.sellers
  add constraint sellers_supervisor_only_for_sellers_check
  check (team_role = 'SELLER' or supervisor_seller_id is null);
alter table gestor.sellers
  add constraint sellers_supervisor_not_self_check
  check (supervisor_seller_id is null or supervisor_seller_id <> id);
-- sellers_organization_id_id_key existe desde 202609220001.
alter table gestor.sellers
  add constraint sellers_supervisor_organization_fkey
  foreign key (organization_id, supervisor_seller_id)
  references gestor.sellers(organization_id, id);

alter table gestor.seller_teams
  add constraint seller_teams_organization_id_id_key unique (organization_id, id);
-- not valid: protege as linhas novas sem travar a migration por dado antigo.
alter table gestor.sellers
  add constraint sellers_team_organization_fkey
  foreign key (organization_id, team_id)
  references gestor.seller_teams(organization_id, id)
  not valid;

create index if not exists sellers_supervisor_idx
  on gestor.sellers(organization_id, supervisor_seller_id)
  where supervisor_seller_id is not null;
create index if not exists customer_accounts_owner_seller_idx
  on gestor.customer_accounts(organization_id, owner_seller_id)
  where owner_seller_id is not null;

comment on column gestor.sellers.team_role is
  'SELLER (vendedor) ou SUPERVISOR. Só SELLER tem supervisor_seller_id.';
comment on column gestor.sellers.supervisor_seller_id is
  'Supervisor responsável (vendedor da mesma organização com team_role SUPERVISOR).';

-- Auditoria por linha (cobre também ajustes feitos pelo service_role).
drop trigger if exists sellers_audit on gestor.sellers;
create trigger sellers_audit
after insert or update or delete on gestor.sellers
for each row execute function gestor_private.audit_row_change();

drop trigger if exists employees_audit on gestor.employees;
create trigger employees_audit
after insert or update or delete on gestor.employees
for each row execute function gestor_private.audit_row_change();

-- ---------------------------------------------------------------------------
-- 3. Escrita direta fechada: só os comandos abaixo (e o service_role) gravam
-- ---------------------------------------------------------------------------
drop policy if exists sellers_member_insert on gestor.sellers;
drop policy if exists sellers_member_update on gestor.sellers;
drop policy if exists seller_teams_member_insert on gestor.seller_teams;
drop policy if exists seller_teams_member_update on gestor.seller_teams;
drop policy if exists employees_member_insert on gestor.employees;
drop policy if exists employees_member_update on gestor.employees;
drop policy if exists seller_team_members_authorized_write on gestor.seller_team_members;

revoke all on table gestor.sellers from anon, authenticated;
revoke all on table gestor.seller_teams from anon, authenticated;
revoke all on table gestor.seller_team_members from anon, authenticated;
revoke all on table gestor.employees from anon, authenticated;
grant select on table gestor.sellers to authenticated;
grant select on table gestor.seller_teams to authenticated;
grant select on table gestor.seller_team_members to authenticated;
grant select on table gestor.employees to authenticated;
grant all on table gestor.sellers to service_role;
grant all on table gestor.seller_teams to service_role;
grant all on table gestor.seller_team_members to service_role;
grant all on table gestor.employees to service_role;

-- ---------------------------------------------------------------------------
-- 4. Funções de apoio
-- ---------------------------------------------------------------------------

-- Quem gerencia a equipe: administrador, gestor comercial ou backend.
create or replace function gestor_private.can_manage_sales_team(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select target_organization_id is not null and (
    coalesce(auth.role(), '') = 'service_role'
    or gestor_private.has_permission(target_organization_id, 'admin.full')
    or gestor_private.has_permission(target_organization_id, 'team.write')
  );
$$;

create or replace function gestor_private.assert_can_manage_sales_team(target_organization_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not gestor_private.can_manage_sales_team(target_organization_id) then
    raise exception 'Só o administrador ou o gestor comercial pode alterar a equipe comercial.'
      using errcode = '42501';
  end if;
end;
$$;

-- Vendedor ligado à conta de quem está logado (para a frente de acessos e
-- para regras futuras de "vendedor vê a própria carteira").
create or replace function gestor_private.current_seller_id(target_organization_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.id
  from gestor.sellers s
  join gestor.employees e
    on e.id = s.employee_id
   and e.organization_id = s.organization_id
  join gestor.organization_memberships m
    on m.id = e.membership_id
   and m.organization_id = s.organization_id
  where s.organization_id = target_organization_id
    and m.profile_id = auth.uid()
    and m.status = 'ACTIVE'
  limit 1;
$$;

-- Lê um uuid do input; texto inválido vira erro 22023 com o nome do campo.
create or replace function gestor_private.sales_team_uuid(input jsonb, field text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return nullif(btrim(coalesce(input->>field, '')), '')::uuid;
exception when invalid_text_representation then
  raise exception 'Identificador inválido em %.', field using errcode = '22023';
end;
$$;

-- Organização do comando (organizationId ou tenantSlug). Quem não é membro
-- recebe "não encontrada", sem saber se a empresa existe.
create or replace function gestor_private.sales_team_organization(input jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.sales_team_uuid(input, 'organizationId');
  v_slug text := nullif(btrim(coalesce(input->>'tenantSlug', '')), '');
begin
  if v_org is null and v_slug is not null then
    select o.id into v_org
    from gestor.organizations o
    where lower(o.slug::text) = lower(v_slug);
  end if;

  if v_org is null
     or not exists (select 1 from gestor.organizations o where o.id = v_org)
     or (coalesce(auth.role(), '') <> 'service_role' and not gestor_private.is_active_member(v_org)) then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;

  return v_org;
end;
$$;

create or replace function gestor_private.sales_team_audit(
  target_organization_id uuid,
  target_table text,
  target_record_id uuid,
  target_action text,
  old_state jsonb,
  new_state jsonb,
  details jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request_id text;
begin
  begin
    v_request_id := nullif(current_setting('request.headers', true), '')::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, old_data, new_data, metadata
  ) values (
    target_organization_id, auth.uid(), v_request_id, 'SALES_TEAM', target_table,
    target_record_id::text, 'STATE_TRANSITION', old_state, new_state,
    jsonb_build_object('action', target_action) || coalesce(details, '{}'::jsonb)
  );
end;
$$;

-- Retrato do vendedor devolvido pelos comandos e gravado na auditoria.
create or replace function gestor_private.sales_team_seller_state(target_seller_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'sellerId', s.id,
    'organizationId', s.organization_id,
    'fullName', p.full_name,
    'referralCode', s.referral_code::text,
    'employeeNumber', e.employee_number,
    'externalEvaSellerId', s.external_eva_seller_id,
    'status', s.status,
    'teamId', s.team_id,
    'teamName', t.name,
    'teamRole', s.team_role,
    'supervisorSellerId', s.supervisor_seller_id,
    'accessLinked', e.membership_id is not null,
    'portfolioCount', (
      select count(*)
      from gestor.customer_accounts ca
      where ca.organization_id = s.organization_id
        and ca.owner_seller_id = s.id
    )
  )
  from gestor.sellers s
  join gestor.employees e on e.id = s.employee_id
  left join gestor.people p on p.id = e.person_id
  left join gestor.seller_teams t on t.id = s.team_id
  where s.id = target_seller_id;
$$;

-- Carrega o vendedor para um comando: confere empresa e permissão e trava a
-- linha. Vendedor de outra empresa responde "não encontrado".
create or replace function gestor_private.sales_team_lock_seller(
  target_seller_id uuid,
  target_organization_id uuid default null
)
returns gestor.sellers
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_seller gestor.sellers%rowtype;
begin
  if target_seller_id is null then
    raise exception 'Informe o vendedor.' using errcode = '22023';
  end if;

  select s.organization_id into v_org from gestor.sellers s where s.id = target_seller_id;
  if v_org is null
     or (target_organization_id is not null and v_org <> target_organization_id)
     or (coalesce(auth.role(), '') <> 'service_role' and not gestor_private.is_active_member(v_org)) then
    raise exception 'Vendedor não encontrado.' using errcode = 'P0002';
  end if;

  perform gestor_private.assert_can_manage_sales_team(v_org);

  -- Mesma trava de command_create_seller, sempre antes da trava da linha:
  -- os comandos da equipe de uma empresa rodam um de cada vez, sem deadlock.
  perform pg_advisory_xact_lock(hashtextextended('sales_team:org:' || v_org::text, 0));
  select * into v_seller from gestor.sellers s where s.id = target_seller_id for update;
  return v_seller;
end;
$$;

-- Equipe por id ou por nome. Nome novo cria a equipe; nome de equipe
-- inativa a reativa. Nome vazio = sem equipe.
create or replace function gestor_private.sales_team_resolve_team(
  target_organization_id uuid,
  target_team_id uuid,
  target_team_name text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_status text;
  v_name text := nullif(regexp_replace(btrim(coalesce(target_team_name, '')), '\s+', ' ', 'g'), '');
begin
  if target_team_id is not null then
    select t.id into v_id
    from gestor.seller_teams t
    where t.id = target_team_id
      and t.organization_id = target_organization_id
      and t.status = 'ACTIVE';
    if v_id is null then
      raise exception 'Equipe não encontrada nesta empresa.' using errcode = 'P0002';
    end if;
    return v_id;
  end if;

  if v_name is null then
    return null;
  end if;
  if char_length(v_name) > 80 then
    raise exception 'O nome da equipe pode ter no máximo 80 caracteres.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('sales_team:team:' || target_organization_id::text || ':' || lower(v_name), 0)
  );

  select t.id, t.status into v_id, v_status
  from gestor.seller_teams t
  where t.organization_id = target_organization_id
    and lower(t.name) = lower(v_name)
  order by (t.status = 'ACTIVE') desc, t.created_at
  limit 1;

  if v_id is null then
    insert into gestor.seller_teams (organization_id, name, status)
    values (target_organization_id, v_name, 'ACTIVE')
    returning id into v_id;
  elsif v_status <> 'ACTIVE' then
    update gestor.seller_teams set status = 'ACTIVE' where id = v_id;
  end if;

  return v_id;
end;
$$;

-- Próximo código de indicação livre (VEND001, VEND002...). Chamar com a trava
-- da organização já tomada.
create or replace function gestor_private.sales_team_next_referral_code(target_organization_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
  v_code text;
begin
  select count(*) + 1 into v_n from gestor.sellers s where s.organization_id = target_organization_id;
  loop
    v_code := 'VEND' || lpad(v_n::text, 3, '0');
    exit when not exists (
      select 1 from gestor.sellers s
      where s.organization_id = target_organization_id
        and upper(s.referral_code::text) = v_code
    );
    v_n := v_n + 1;
  end loop;
  return v_code;
end;
$$;

-- Normaliza e valida o código de indicação (letras, números, _ e -).
create or replace function gestor_private.sales_team_referral_code(value text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_code text := upper(btrim(coalesce(value, '')));
begin
  if v_code = '' then
    return null;
  end if;
  if v_code !~ '^[A-Z0-9_-]{3,30}$' then
    raise exception 'O código de indicação deve ter de 3 a 30 letras, números, - ou _, sem espaços.'
      using errcode = '22023';
  end if;
  return v_code;
end;
$$;

-- Supervisor válido para um vendedor da organização.
create or replace function gestor_private.sales_team_assert_supervisor(
  target_organization_id uuid,
  target_supervisor_id uuid,
  target_seller_id uuid default null
)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_supervisor gestor.sellers%rowtype;
begin
  if target_supervisor_id is null then
    return;
  end if;
  if target_seller_id is not null and target_supervisor_id = target_seller_id then
    raise exception 'O vendedor não pode ser supervisor de si mesmo.' using errcode = '22023';
  end if;

  select * into v_supervisor
  from gestor.sellers s
  where s.id = target_supervisor_id
    and s.organization_id = target_organization_id;

  if v_supervisor.id is null then
    raise exception 'Supervisor não encontrado nesta empresa.' using errcode = 'P0002';
  end if;
  if v_supervisor.team_role <> 'SUPERVISOR' then
    raise exception 'A pessoa escolhida não tem a função de supervisor.' using errcode = '22023';
  end if;
  if v_supervisor.status <> 'ACTIVE' then
    raise exception 'O supervisor escolhido não está ativo.' using errcode = '22023';
  end if;
end;
$$;

-- Mantém seller_team_members (202609200002) igual a sellers.team_id/status.
create or replace function gestor_private.sync_seller_team_membership(target_seller_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_seller gestor.sellers%rowtype;
  v_now timestamptz := timezone('utc', now());
  v_status text;
begin
  select * into v_seller from gestor.sellers s where s.id = target_seller_id;
  if v_seller.id is null then
    return;
  end if;
  v_status := case when v_seller.status = 'ACTIVE' then 'ACTIVE' else 'INACTIVE' end;

  update gestor.seller_team_members m
  set status = 'INACTIVE',
      left_at = coalesce(m.left_at, v_now)
  where m.seller_id = v_seller.id
    and m.status = 'ACTIVE'
    and (v_seller.team_id is null or m.team_id <> v_seller.team_id);

  if v_seller.team_id is not null then
    insert into gestor.seller_team_members as m (
      organization_id, team_id, seller_id, member_role, status, joined_at, left_at
    ) values (
      v_seller.organization_id, v_seller.team_id, v_seller.id, v_seller.team_role, v_status,
      v_now, case when v_status = 'ACTIVE' then null else v_now end
    )
    on conflict (team_id, seller_id) do update set
      member_role = excluded.member_role,
      status = excluded.status,
      joined_at = case
        when m.status = 'INACTIVE' and excluded.status = 'ACTIVE' then excluded.joined_at
        else m.joined_at
      end,
      left_at = case
        when excluded.status = 'ACTIVE' then null
        else coalesce(m.left_at, excluded.left_at)
      end;
  end if;
end;
$$;

-- Liga (ou desliga) a conta de acesso do vendedor: employees.membership_id.
-- Aceita profileId ou e-mail de uma conta que já é membro da organização. O
-- e-mail só é usado para localizar a conta; não é guardado no vendedor.
-- Devolve LINKED, UNLINKED, UNCHANGED ou NOT_FOUND (só quando strict = false).
create or replace function gestor_private.sales_team_link_access(
  target_seller_id uuid,
  target_profile_id uuid,
  target_email text,
  strict boolean default true
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_seller gestor.sellers%rowtype;
  v_employee gestor.employees%rowtype;
  v_membership_id uuid;
  v_email text := lower(btrim(coalesce(target_email, '')));
begin
  select * into v_seller from gestor.sellers s where s.id = target_seller_id;
  select * into v_employee from gestor.employees e where e.id = v_seller.employee_id for update;

  if target_profile_id is null and v_email = '' then
    if v_employee.membership_id is null then
      return 'UNCHANGED';
    end if;
    update gestor.employees set membership_id = null where id = v_employee.id;
    return 'UNLINKED';
  end if;

  if target_profile_id is null and v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Informe um e-mail válido para a conta de acesso.' using errcode = '22023';
  end if;

  select m.id into v_membership_id
  from gestor.organization_memberships m
  where m.organization_id = v_seller.organization_id
    and m.status in ('ACTIVE', 'INVITED')
    and (
      (target_profile_id is not null and m.profile_id = target_profile_id)
      or (
        target_profile_id is null
        and exists (
          select 1 from auth.users au
          where au.id = m.profile_id
            and lower(au.email) = v_email
        )
      )
    )
  order by (m.status = 'ACTIVE') desc
  limit 1;

  if v_membership_id is null then
    if strict then
      raise exception 'Não há conta de acesso ativa com esses dados nesta empresa.' using errcode = 'P0002';
    end if;
    return 'NOT_FOUND';
  end if;

  if v_employee.membership_id = v_membership_id then
    return 'UNCHANGED';
  end if;

  if exists (
    select 1 from gestor.employees e
    where e.membership_id = v_membership_id
      and e.id <> v_employee.id
  ) then
    raise exception 'Essa conta de acesso já está ligada a outro vendedor ou funcionário.'
      using errcode = '23505';
  end if;

  update gestor.employees set membership_id = v_membership_id where id = v_employee.id;
  return 'LINKED';
end;
$$;

-- Trocar o vendedor responsável de um cliente é transferência de carteira:
-- exige a mesma permissão de quem gerencia a equipe. Backend (service_role ou
-- sem JWT, como migrations e jobs internos) segue livre.
create or replace function gestor_private.guard_customer_account_owner_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.owner_seller_id is distinct from old.owner_seller_id
     and auth.uid() is not null
     and coalesce(auth.role(), '') <> 'service_role'
     and not gestor_private.can_manage_sales_team(new.organization_id) then
    raise exception 'Só o administrador ou o gestor comercial pode trocar o vendedor responsável.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists customer_accounts_owner_seller_guard on gestor.customer_accounts;
create trigger customer_accounts_owner_seller_guard
before update of owner_seller_id on gestor.customer_accounts
for each row execute function gestor_private.guard_customer_account_owner_change();

-- ---------------------------------------------------------------------------
-- 5. Leitura: v_team_summary ganha supervisor, função, acesso e carteira
-- ---------------------------------------------------------------------------
-- As colunas antigas ficam na mesma ordem; as novas entram no fim.
create or replace view gestor.v_team_summary
with (security_invoker = true)
as
select
  seller.id,
  seller.organization_id,
  person.full_name,
  employee.employee_number,
  seller.referral_code,
  seller.external_eva_seller_id,
  seller.status,
  team.name as team_name,
  count(distinct orders.id) filter (
    where orders.created_at >= date_trunc('month', timezone('utc', now()))
  ) as sales_this_month,
  seller.team_id,
  seller.team_role,
  seller.supervisor_seller_id,
  supervisor_person.full_name as supervisor_name,
  (employee.membership_id is not null) as access_linked,
  case
    when employee.membership_id is null then 'NONE'
    else coalesce(membership.status, 'UNKNOWN')
  end as access_status,
  (
    select count(*)
    from gestor.customer_accounts account
    where account.organization_id = seller.organization_id
      and account.owner_seller_id = seller.id
  ) as portfolio_count,
  seller.updated_at
from gestor.sellers seller
join gestor.employees employee on employee.id = seller.employee_id
join gestor.people person on person.id = employee.person_id
left join gestor.seller_teams team on team.id = seller.team_id
left join gestor.orders orders on orders.seller_id = seller.id
left join gestor.organization_memberships membership
  on membership.id = employee.membership_id
 and membership.organization_id = seller.organization_id
left join gestor.sellers supervisor
  on supervisor.id = seller.supervisor_seller_id
 and supervisor.organization_id = seller.organization_id
left join gestor.employees supervisor_employee on supervisor_employee.id = supervisor.employee_id
left join gestor.people supervisor_person on supervisor_person.id = supervisor_employee.person_id
group by
  seller.id,
  seller.organization_id,
  person.full_name,
  employee.employee_number,
  seller.referral_code,
  seller.external_eva_seller_id,
  seller.status,
  team.name,
  seller.team_id,
  seller.team_role,
  seller.supervisor_seller_id,
  supervisor_person.full_name,
  employee.membership_id,
  membership.status,
  seller.updated_at;

revoke all on gestor.v_team_summary from anon;
grant select on gestor.v_team_summary to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Contexto da tela e comandos
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug}
-- Devolve a organização, se quem está logado pode gerenciar a equipe e as
-- equipes ativas (inclusive as que ainda não têm vendedor).
create or replace function gestor.sales_team_context(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;
  v_org := gestor_private.sales_team_organization(input);

  return jsonb_build_object(
    'organizationId', v_org,
    'canManage', gestor_private.can_manage_sales_team(v_org),
    'currentSellerId', gestor_private.current_seller_id(v_org),
    'teams', coalesce((
      select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by lower(t.name))
      from gestor.seller_teams t
      where t.organization_id = v_org
        and t.status = 'ACTIVE'
    ), '[]'::jsonb)
  );
end;
$$;

-- input: {organizationId | tenantSlug, fullName, referralCode?, employeeNumber?,
--         externalEvaSellerId?, teamId? | teamName?, teamRole? (SELLER|SUPERVISOR),
--         supervisorSellerId?, accessProfileId? | accessEmail?, idempotencyKey?}
-- Código de indicação vazio gera VEND001, VEND002... O e-mail de acesso só liga
-- uma conta que já existe na empresa (accessStatus NOT_FOUND se não houver).
create or replace function gestor.command_create_seller(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_key text := nullif(btrim(coalesce(input->>'idempotencyKey', '')), '');
  v_scope text;
  v_existing jsonb;
  v_name text := regexp_replace(btrim(coalesce(input->>'fullName', '')), '\s+', ' ', 'g');
  v_code text;
  v_employee_number text := nullif(btrim(coalesce(input->>'employeeNumber', '')), '');
  v_external_id text := nullif(btrim(coalesce(input->>'externalEvaSellerId', '')), '');
  v_role text := upper(coalesce(nullif(btrim(coalesce(input->>'teamRole', '')), ''), 'SELLER'));
  v_supervisor uuid;
  v_team uuid;
  v_access_profile uuid;
  v_access_email text := nullif(btrim(coalesce(input->>'accessEmail', '')), '');
  v_access_status text := 'NONE';
  v_person uuid;
  v_employee uuid;
  v_seller uuid;
  v_response jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  v_org := gestor_private.sales_team_organization(input);
  perform gestor_private.assert_can_manage_sales_team(v_org);

  -- Trava da organização antes da chave de idempotência: um clique duplo
  -- espera o primeiro terminar e recebe a mesma resposta.
  perform pg_advisory_xact_lock(hashtextextended('sales_team:org:' || v_org::text, 0));

  if v_key is not null then
    v_scope := 'sales_team:create_seller:' || v_org::text;
    v_existing := gestor_private.get_idempotent_response(v_scope, v_key, input);
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  v_supervisor := gestor_private.sales_team_uuid(input, 'supervisorSellerId');
  v_access_profile := gestor_private.sales_team_uuid(input, 'accessProfileId');

  if char_length(v_name) < 3 or char_length(v_name) > 120 then
    raise exception 'Informe o nome completo do vendedor (de 3 a 120 caracteres).' using errcode = '22023';
  end if;
  if v_role not in ('SELLER', 'SUPERVISOR') then
    raise exception 'A função deve ser vendedor (SELLER) ou supervisor (SUPERVISOR).' using errcode = '22023';
  end if;
  if v_role = 'SUPERVISOR' and v_supervisor is not null then
    raise exception 'Supervisor não tem supervisor.' using errcode = '22023';
  end if;
  if v_employee_number is not null and char_length(v_employee_number) > 30 then
    raise exception 'A matrícula pode ter no máximo 30 caracteres.' using errcode = '22023';
  end if;
  if v_external_id is not null and char_length(v_external_id) > 80 then
    raise exception 'O código do vendedor na EVA pode ter no máximo 80 caracteres.' using errcode = '22023';
  end if;
  v_code := gestor_private.sales_team_referral_code(input->>'referralCode');

  if v_code is null then
    v_code := gestor_private.sales_team_next_referral_code(v_org);
  elsif exists (
    select 1 from gestor.sellers s
    where s.organization_id = v_org and upper(s.referral_code::text) = v_code
  ) then
    raise exception 'Já existe um vendedor com o código de indicação %.', v_code using errcode = '23505';
  end if;
  if v_external_id is not null and exists (
    select 1 from gestor.sellers s
    where s.organization_id = v_org and s.external_eva_seller_id = v_external_id
  ) then
    raise exception 'Já existe um vendedor com esse código da EVA.' using errcode = '23505';
  end if;
  if v_employee_number is not null and exists (
    select 1 from gestor.employees e
    where e.organization_id = v_org and e.employee_number = v_employee_number
  ) then
    raise exception 'Já existe uma pessoa com essa matrícula.' using errcode = '23505';
  end if;

  perform gestor_private.sales_team_assert_supervisor(v_org, v_supervisor);
  v_team := gestor_private.sales_team_resolve_team(
    v_org, gestor_private.sales_team_uuid(input, 'teamId'), input->>'teamName'
  );

  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);

  insert into gestor.people (organization_id, full_name, source, status, created_by)
  values (
    v_org, v_name, 'MANUAL', 'ACTIVE',
    (select p.id from gestor.profiles p where p.id = auth.uid())
  )
  returning id into v_person;

  insert into gestor.employees (organization_id, person_id, employee_number, department, title, status)
  values (
    v_org, v_person, v_employee_number, 'Comercial',
    case when v_role = 'SUPERVISOR' then 'Supervisor' else 'Vendedor' end,
    'ACTIVE'
  )
  returning id into v_employee;

  insert into gestor.sellers (
    organization_id, employee_id, team_id, external_eva_seller_id, referral_code,
    status, team_role, supervisor_seller_id, status_changed_at, created_by, updated_by
  ) values (
    v_org, v_employee, v_team, v_external_id, v_code,
    'ACTIVE', v_role, v_supervisor, timezone('utc', now()),
    (select p.id from gestor.profiles p where p.id = auth.uid()),
    (select p.id from gestor.profiles p where p.id = auth.uid())
  )
  returning id into v_seller;

  perform gestor_private.sync_seller_team_membership(v_seller);

  if v_access_profile is not null or v_access_email is not null then
    v_access_status := gestor_private.sales_team_link_access(v_seller, v_access_profile, v_access_email, false);
  end if;

  v_response := gestor_private.sales_team_seller_state(v_seller);
  perform gestor_private.sales_team_audit(
    v_org, 'sellers', v_seller, 'CREATE_SELLER', null, v_response,
    jsonb_build_object('accessStatus', v_access_status)
  );

  v_response := v_response || jsonb_build_object('created', true, 'accessStatus', v_access_status);
  if v_key is not null then
    perform gestor_private.save_idempotent_response(v_org, v_scope, v_key, input, v_response);
  end if;
  return v_response;
end;
$$;

-- input: {sellerId, organizationId?, fullName?, referralCode?, employeeNumber?,
--         externalEvaSellerId?, teamId? | teamName?, teamRole?}
-- Só muda o que vier no input. employeeNumber, externalEvaSellerId e
-- teamName vazios limpam o campo.
create or replace function gestor.command_update_seller(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_seller gestor.sellers%rowtype;
  v_employee gestor.employees%rowtype;
  v_before jsonb;
  v_after jsonb;
  v_name text;
  v_code text;
  v_role text;
  v_value text;
  v_team uuid;
  v_changed text[] := '{}';
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  v_seller := gestor_private.sales_team_lock_seller(
    gestor_private.sales_team_uuid(input, 'sellerId'), gestor_private.sales_team_uuid(input, 'organizationId')
  );
  select * into v_employee from gestor.employees e where e.id = v_seller.employee_id for update;
  v_before := gestor_private.sales_team_seller_state(v_seller.id);
  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);

  if input ? 'fullName' then
    v_name := regexp_replace(btrim(coalesce(input->>'fullName', '')), '\s+', ' ', 'g');
    if char_length(v_name) < 3 or char_length(v_name) > 120 then
      raise exception 'Informe o nome completo do vendedor (de 3 a 120 caracteres).' using errcode = '22023';
    end if;
    if v_name is distinct from (v_before->>'fullName') then
      update gestor.people set full_name = v_name, updated_at = timezone('utc', now())
      where id = v_employee.person_id;
      v_changed := array_append(v_changed, 'fullName');
    end if;
  end if;

  if input ? 'referralCode' then
    v_code := gestor_private.sales_team_referral_code(input->>'referralCode');
    if v_code is null then
      raise exception 'O código de indicação não pode ficar vazio.' using errcode = '22023';
    end if;
    if v_code <> upper(v_seller.referral_code::text) then
      if exists (
        select 1 from gestor.sellers s
        where s.organization_id = v_seller.organization_id
          and s.id <> v_seller.id
          and upper(s.referral_code::text) = v_code
      ) then
        raise exception 'Já existe um vendedor com o código de indicação %.', v_code using errcode = '23505';
      end if;
      update gestor.sellers set referral_code = v_code where id = v_seller.id;
      v_changed := array_append(v_changed, 'referralCode');
    end if;
  end if;

  if input ? 'employeeNumber' then
    v_value := nullif(btrim(coalesce(input->>'employeeNumber', '')), '');
    if v_value is not null and char_length(v_value) > 30 then
      raise exception 'A matrícula pode ter no máximo 30 caracteres.' using errcode = '22023';
    end if;
    if v_value is distinct from v_employee.employee_number then
      if v_value is not null and exists (
        select 1 from gestor.employees e
        where e.organization_id = v_seller.organization_id
          and e.id <> v_employee.id
          and e.employee_number = v_value
      ) then
        raise exception 'Já existe uma pessoa com essa matrícula.' using errcode = '23505';
      end if;
      update gestor.employees set employee_number = v_value where id = v_employee.id;
      v_changed := array_append(v_changed, 'employeeNumber');
    end if;
  end if;

  if input ? 'externalEvaSellerId' then
    v_value := nullif(btrim(coalesce(input->>'externalEvaSellerId', '')), '');
    if v_value is not null and char_length(v_value) > 80 then
      raise exception 'O código do vendedor na EVA pode ter no máximo 80 caracteres.' using errcode = '22023';
    end if;
    if v_value is distinct from v_seller.external_eva_seller_id then
      if v_value is not null and exists (
        select 1 from gestor.sellers s
        where s.organization_id = v_seller.organization_id
          and s.id <> v_seller.id
          and s.external_eva_seller_id = v_value
      ) then
        raise exception 'Já existe um vendedor com esse código da EVA.' using errcode = '23505';
      end if;
      update gestor.sellers set external_eva_seller_id = v_value where id = v_seller.id;
      v_changed := array_append(v_changed, 'externalEvaSellerId');
    end if;
  end if;

  if input ? 'teamId' or input ? 'teamName' then
    v_team := gestor_private.sales_team_resolve_team(
      v_seller.organization_id, gestor_private.sales_team_uuid(input, 'teamId'), input->>'teamName'
    );
    if v_team is distinct from v_seller.team_id then
      update gestor.sellers set team_id = v_team where id = v_seller.id;
      v_changed := array_append(v_changed, 'team');
    end if;
  end if;

  if input ? 'teamRole' then
    v_role := upper(btrim(coalesce(input->>'teamRole', '')));
    if v_role not in ('SELLER', 'SUPERVISOR') then
      raise exception 'A função deve ser vendedor (SELLER) ou supervisor (SUPERVISOR).' using errcode = '22023';
    end if;
    if v_role <> v_seller.team_role then
      if v_role = 'SELLER' and exists (
        select 1 from gestor.sellers s
        where s.supervisor_seller_id = v_seller.id
          and s.status <> 'INACTIVE'
      ) then
        raise exception 'Este supervisor ainda tem vendedores. Troque o supervisor deles antes de mudar a função.'
          using errcode = '55000';
      end if;
      -- Supervisor não tem supervisor: a promoção limpa o vínculo anterior.
      update gestor.sellers
      set team_role = v_role,
          supervisor_seller_id = case when v_role = 'SUPERVISOR' then null else supervisor_seller_id end
      where id = v_seller.id;
      update gestor.employees
      set title = case when v_role = 'SUPERVISOR' then 'Supervisor' else 'Vendedor' end
      where id = v_employee.id;
      v_changed := array_append(v_changed, 'teamRole');
    end if;
  end if;

  if cardinality(v_changed) > 0 then
    update gestor.sellers set updated_by = (select p.id from gestor.profiles p where p.id = auth.uid())
    where id = v_seller.id;
    perform gestor_private.sync_seller_team_membership(v_seller.id);
  end if;

  v_after := gestor_private.sales_team_seller_state(v_seller.id);
  if cardinality(v_changed) > 0 then
    perform gestor_private.sales_team_audit(
      v_seller.organization_id, 'sellers', v_seller.id, 'UPDATE_SELLER', v_before, v_after,
      jsonb_build_object('changedFields', to_jsonb(v_changed))
    );
  end if;

  return v_after || jsonb_build_object('changed', cardinality(v_changed) > 0, 'changedFields', to_jsonb(v_changed));
end;
$$;

-- input: {sellerId, organizationId?, status (ACTIVE|SUSPENDED|INACTIVE), reason?}
-- Suspenso: some do cadastro de cliente e do link de indicação, mantém a
-- carteira. Desligado (INACTIVE): só sem carteira e sem vendedores sob ele.
-- O motivo fica só na auditoria.
create or replace function gestor.command_set_seller_status(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_seller gestor.sellers%rowtype;
  v_status text := upper(btrim(coalesce(input->>'status', '')));
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
  v_before jsonb;
  v_after jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;
  if v_status not in ('ACTIVE', 'SUSPENDED', 'INACTIVE') then
    raise exception 'A situação deve ser ACTIVE, SUSPENDED ou INACTIVE.' using errcode = '22023';
  end if;
  if v_reason is not null and char_length(v_reason) > 300 then
    raise exception 'O motivo pode ter no máximo 300 caracteres.' using errcode = '22023';
  end if;

  v_seller := gestor_private.sales_team_lock_seller(
    gestor_private.sales_team_uuid(input, 'sellerId'), gestor_private.sales_team_uuid(input, 'organizationId')
  );
  v_before := gestor_private.sales_team_seller_state(v_seller.id);

  if v_seller.status = v_status then
    return v_before || jsonb_build_object('changed', false);
  end if;

  if v_status = 'INACTIVE' then
    if (v_before->>'portfolioCount')::integer > 0 then
      raise exception 'Transfira a carteira deste vendedor antes de desligá-lo.' using errcode = '55000';
    end if;
    if exists (
      select 1 from gestor.sellers s
      where s.supervisor_seller_id = v_seller.id
        and s.status <> 'INACTIVE'
    ) then
      raise exception 'Este supervisor ainda tem vendedores. Troque o supervisor deles antes de desligá-lo.'
        using errcode = '55000';
    end if;
  end if;

  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);
  update gestor.sellers
  set status = v_status,
      status_changed_at = timezone('utc', now()),
      updated_by = (select p.id from gestor.profiles p where p.id = auth.uid())
  where id = v_seller.id;
  perform gestor_private.sync_seller_team_membership(v_seller.id);

  v_after := gestor_private.sales_team_seller_state(v_seller.id);
  perform gestor_private.sales_team_audit(
    v_seller.organization_id, 'sellers', v_seller.id,
    case v_status
      when 'ACTIVE' then 'REACTIVATE_SELLER'
      when 'SUSPENDED' then 'SUSPEND_SELLER'
      else 'DEACTIVATE_SELLER'
    end,
    v_before, v_after,
    case when v_reason is null then '{}'::jsonb else jsonb_build_object('reason', v_reason) end
  );

  return v_after || jsonb_build_object('changed', true);
end;
$$;

-- input: {sellerId, organizationId?, supervisorSellerId (null limpa)}
create or replace function gestor.command_assign_seller_supervisor(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_seller gestor.sellers%rowtype;
  v_supervisor uuid;
  v_before jsonb;
  v_after jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  v_seller := gestor_private.sales_team_lock_seller(
    gestor_private.sales_team_uuid(input, 'sellerId'), gestor_private.sales_team_uuid(input, 'organizationId')
  );
  v_supervisor := gestor_private.sales_team_uuid(input, 'supervisorSellerId');

  if v_seller.team_role <> 'SELLER' then
    raise exception 'Supervisor não tem supervisor.' using errcode = '22023';
  end if;
  v_before := gestor_private.sales_team_seller_state(v_seller.id);
  if v_supervisor is not distinct from v_seller.supervisor_seller_id then
    return v_before || jsonb_build_object('changed', false);
  end if;
  perform gestor_private.sales_team_assert_supervisor(v_seller.organization_id, v_supervisor, v_seller.id);

  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);
  update gestor.sellers
  set supervisor_seller_id = v_supervisor,
      updated_by = (select p.id from gestor.profiles p where p.id = auth.uid())
  where id = v_seller.id;

  v_after := gestor_private.sales_team_seller_state(v_seller.id);
  perform gestor_private.sales_team_audit(
    v_seller.organization_id, 'sellers', v_seller.id, 'ASSIGN_SUPERVISOR', v_before, v_after, null
  );
  return v_after || jsonb_build_object('changed', true);
end;
$$;

-- input: {fromSellerId, toSellerId, organizationId?, customerAccountIds?: uuid[], reason?}
-- Move a carteira (customer_accounts.owner_seller_id) de um vendedor para
-- outro, inteira ou só os clientes listados. Vendas e comissões já lançadas
-- continuam com o vendedor original.
create or replace function gestor.command_transfer_seller_portfolio(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_from_id uuid;
  v_to_id uuid;
  v_org uuid;
  v_from gestor.sellers%rowtype;
  v_to gestor.sellers%rowtype;
  v_ids uuid[];
  v_requested integer;
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
  v_moved uuid[];
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  v_from_id := gestor_private.sales_team_uuid(input, 'fromSellerId');
  v_to_id := gestor_private.sales_team_uuid(input, 'toSellerId');
  v_org := gestor_private.sales_team_uuid(input, 'organizationId');
  if v_from_id is null or v_to_id is null then
    raise exception 'Informe o vendedor de origem e o de destino.' using errcode = '22023';
  end if;
  if v_from_id = v_to_id then
    raise exception 'Escolha um vendedor de destino diferente do de origem.' using errcode = '22023';
  end if;
  if v_reason is not null and char_length(v_reason) > 300 then
    raise exception 'O motivo pode ter no máximo 300 caracteres.' using errcode = '22023';
  end if;

  if input ? 'customerAccountIds' and jsonb_typeof(input->'customerAccountIds') <> 'null' then
    if jsonb_typeof(input->'customerAccountIds') <> 'array' then
      raise exception 'customerAccountIds deve ser uma lista.' using errcode = '22023';
    end if;
    begin
      select coalesce(array_agg(distinct value::uuid), '{}')
      into v_ids
      from jsonb_array_elements_text(input->'customerAccountIds') as item(value);
    exception when invalid_text_representation then
      raise exception 'Identificador inválido em customerAccountIds.' using errcode = '22023';
    end;
    if cardinality(v_ids) = 0 then
      raise exception 'Escolha ao menos um cliente para transferir.' using errcode = '22023';
    end if;
  end if;

  -- Ordem fixa das travas evita deadlock entre transferências cruzadas.
  if v_from_id < v_to_id then
    v_from := gestor_private.sales_team_lock_seller(v_from_id, v_org);
    v_to := gestor_private.sales_team_lock_seller(v_to_id, v_from.organization_id);
  else
    v_to := gestor_private.sales_team_lock_seller(v_to_id, v_org);
    v_from := gestor_private.sales_team_lock_seller(v_from_id, v_to.organization_id);
  end if;
  v_org := v_from.organization_id;

  if v_to.status <> 'ACTIVE' then
    raise exception 'O vendedor de destino precisa estar ativo.' using errcode = '22023';
  end if;

  if v_ids is not null then
    v_requested := cardinality(v_ids);
    if (
      select count(*)
      from gestor.customer_accounts ca
      where ca.organization_id = v_org
        and ca.owner_seller_id = v_from.id
        and ca.id = any(v_ids)
    ) <> v_requested then
      raise exception 'Algum cliente escolhido não está na carteira do vendedor de origem.' using errcode = '22023';
    end if;
  end if;

  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);
  with moved as (
    update gestor.customer_accounts ca
    set owner_seller_id = v_to.id,
        updated_at = timezone('utc', now())
    where ca.organization_id = v_org
      and ca.owner_seller_id = v_from.id
      and (v_ids is null or ca.id = any(v_ids))
    returning ca.id
  )
  select coalesce(array_agg(id order by id), '{}') into v_moved from moved;

  if cardinality(v_moved) > 0 then
    perform gestor_private.sales_team_audit(
      v_org, 'customer_accounts', v_from.id, 'TRANSFER_PORTFOLIO',
      jsonb_build_object('ownerSellerId', v_from.id),
      jsonb_build_object('ownerSellerId', v_to.id),
      jsonb_build_object(
        'fromSellerId', v_from.id,
        'toSellerId', v_to.id,
        'transferredCount', cardinality(v_moved),
        'customerAccountIds', to_jsonb(v_moved)
      ) || case when v_reason is null then '{}'::jsonb else jsonb_build_object('reason', v_reason) end
    );
  end if;

  return jsonb_build_object(
    'organizationId', v_org,
    'fromSellerId', v_from.id,
    'toSellerId', v_to.id,
    'transferredCount', cardinality(v_moved),
    'customerAccountIds', to_jsonb(v_moved)
  );
end;
$$;

-- input: {sellerId, organizationId?, profileId? | email?, unlink?: true}
-- Liga o vendedor a uma conta de acesso que já é membro da empresa (para a
-- frente de acessos), ou desliga com unlink. Não cria conta nem convite.
create or replace function gestor.command_link_seller_access(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_seller gestor.sellers%rowtype;
  v_profile uuid;
  v_email text := nullif(btrim(coalesce(input->>'email', '')), '');
  v_unlink boolean := coalesce((input->>'unlink')::boolean, false);
  v_before jsonb;
  v_result text;
  v_after jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  v_seller := gestor_private.sales_team_lock_seller(
    gestor_private.sales_team_uuid(input, 'sellerId'), gestor_private.sales_team_uuid(input, 'organizationId')
  );
  v_profile := gestor_private.sales_team_uuid(input, 'profileId');
  if not v_unlink and v_profile is null and v_email is null then
    raise exception 'Informe a conta de acesso (profileId ou e-mail) ou use unlink.' using errcode = '22023';
  end if;

  v_before := gestor_private.sales_team_seller_state(v_seller.id);
  perform set_config('gestor_private.audit_source', 'SALES_TEAM', true);
  if v_unlink then
    v_result := gestor_private.sales_team_link_access(v_seller.id, null, null, true);
  else
    v_result := gestor_private.sales_team_link_access(v_seller.id, v_profile, v_email, true);
  end if;
  v_after := gestor_private.sales_team_seller_state(v_seller.id);

  if v_result in ('LINKED', 'UNLINKED') then
    update gestor.sellers
    set updated_by = (select p.id from gestor.profiles p where p.id = auth.uid())
    where id = v_seller.id;
    perform gestor_private.sales_team_audit(
      v_seller.organization_id, 'sellers', v_seller.id,
      case when v_result = 'LINKED' then 'LINK_ACCESS' else 'UNLINK_ACCESS' end,
      v_before, v_after, null
    );
  end if;

  return v_after || jsonb_build_object('accessStatus', v_result, 'changed', v_result in ('LINKED', 'UNLINKED'));
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Privilégios
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.apply_sales_team_roles(uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_on_module_entitlement() from public, anon, authenticated;
revoke all on function gestor_private.assert_can_manage_sales_team(uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_uuid(jsonb, text) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_organization(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_audit(uuid, text, uuid, text, jsonb, jsonb, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_seller_state(uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_lock_seller(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_resolve_team(uuid, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_next_referral_code(uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_referral_code(text) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_assert_supervisor(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.sync_seller_team_membership(uuid) from public, anon, authenticated;
revoke all on function gestor_private.sales_team_link_access(uuid, uuid, text, boolean) from public, anon, authenticated;
revoke all on function gestor_private.guard_customer_account_owner_change() from public, anon, authenticated;
grant execute on function gestor_private.apply_sales_team_roles(uuid) to service_role;

-- Usadas em regras de leitura futuras (RLS por papel): authenticated executa.
revoke all on function gestor_private.can_manage_sales_team(uuid) from public, anon;
revoke all on function gestor_private.current_seller_id(uuid) from public, anon;
grant execute on function gestor_private.can_manage_sales_team(uuid) to authenticated, service_role;
grant execute on function gestor_private.current_seller_id(uuid) to authenticated, service_role;

revoke all on function gestor.sales_team_context(jsonb) from public, anon;
revoke all on function gestor.command_create_seller(jsonb) from public, anon;
revoke all on function gestor.command_update_seller(jsonb) from public, anon;
revoke all on function gestor.command_set_seller_status(jsonb) from public, anon;
revoke all on function gestor.command_assign_seller_supervisor(jsonb) from public, anon;
revoke all on function gestor.command_transfer_seller_portfolio(jsonb) from public, anon;
revoke all on function gestor.command_link_seller_access(jsonb) from public, anon;
grant execute on function gestor.sales_team_context(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_seller(jsonb) to authenticated, service_role;
grant execute on function gestor.command_update_seller(jsonb) to authenticated, service_role;
grant execute on function gestor.command_set_seller_status(jsonb) to authenticated, service_role;
grant execute on function gestor.command_assign_seller_supervisor(jsonb) to authenticated, service_role;
grant execute on function gestor.command_transfer_seller_portfolio(jsonb) to authenticated, service_role;
grant execute on function gestor.command_link_seller_access(jsonb) to authenticated, service_role;

commit;

reset search_path;
