-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200310_rls_por_papel.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente I18 / L18 (Cruzeiro do Sul): permissões por cargo e fila de
-- integração só do servidor.
--
-- Antes desta migration (base 621d2bc4, 99 migrations):
--   * 52 tabelas com organization_id deixavam qualquer membro ativo da empresa
--     incluir e alterar direto pela API (gestor_private.is_active_member), sem olhar o
--     cargo: pessoas, famílias, pedidos, assinaturas, faturas, regras de
--     divisão, consentimento de privacidade, telemedicina, fila de integração
--     (integration_inbox/outbox), conexões, chaves de idempotência etc.;
--   * um vendedor podia gravar na integration_inbox um "pagamento confirmado"
--     falso que o integration-worker trata como verdadeiro, mudar a própria
--     atribuição de venda (base da comissão) e forjar consentimento;
--   * a equipe da Yatta (platform_members, qualquer papel) lia dados de
--     negócio de todas as empresas (cerca de 40 tabelas de clientes,
--     cobrança, importação, mensagens e fluxos) sem sessão de suporte;
--   * o padrão do Supabase (pg_default_acl) dava a anon e authenticated
--     acesso a toda tabela e função nova do schema gestor;
--   * idempotency_keys era única por (scope, idempotency_key), sem a empresa:
--     a chave de uma empresa bloqueava a outra e a leitura em
--     gestor_private.get_idempotent_response devolvia a resposta guardada antes da
--     checagem de permissão do comando.
--
-- Depois:
--   1. Escrita direta só para quem tem a permissão do cargo
--      (gestor_private.has_permission / gestor_private.has_any_permission). Leitura sensível
--      (financeiro, comissão, óbito, saúde/telemedicina, documentos,
--      importação, mensagens) só para os cargos certos.
--   2. Fila de integração (inbox, outbox, dead letter), eventos de
--      telemedicina, idempotência, numeração, referências externas e
--      consentimento de privacidade: escrita só pelo servidor (service_role e
--      funções SECURITY DEFINER), nenhuma política de escrita para authenticated.
--   3. Carteira do vendedor (configurável em gestor.organization_access_rules,
--      PENDENTE DO CLIENTE): na Luto (módulo funeral_assistance ou
--      telemedicine) o padrão é OWN: o vendedor vê os próprios clientes e
--      vendas (supervisor vê também a equipe), os planos e, se
--      seller_sees_own_billing, as faturas dos próprios clientes. Não vê
--      financeiro de outros, comissão de outros, óbito nem saúde. Nas outras
--      empresas (Celomar) o padrão é ALL, como antes.
--   4. Equipe da plataforma lê dados de negócio só com sessão de suporte
--      ativa (gestor.command_open_support_session), registrada em
--      platform_support_actions e audit_logs. Tabelas de controle da
--      plataforma (tenants, módulos, saúde, jobs, modelos) seguem como antes.
--   5. pg_default_acl: anon e authenticated sem acesso automático a tabela,
--      sequência e função nova do schema gestor (service_role continua).
--      O EXECUTE de PUBLIC em função nova é padrão global do Postgres e fica
--      como está: cada migration segue revogando de public e anon (regra do
--      projeto, conferida pelo teste 101).
--   6. idempotency_keys única por (organization_id, scope, idempotency_key).
--
-- Celomar (Flow): os usuários do Celomar são OWNER (admin.full e todas as
-- permissões), e as telas do Flow só gravam por RPC SECURITY DEFINER ou Edge
-- Function. O OWNER passa em todas as novas checagens.

-- ---------------------------------------------------------------------------
-- 1. Permissão "ver toda a carteira"
-- ---------------------------------------------------------------------------
insert into gestor.permissions (code, description) values
  ('customers.read_all', 'Ver todos os clientes e vendas da empresa, não só a própria carteira')
on conflict (code) do update set description = excluded.description;

-- O OWNER tem todas as permissões (gestor_private.apply_default_tenant_roles já dá ao
-- OWNER tudo o que existir em gestor.permissions quando a empresa nasce).
insert into gestor.role_permissions (role_id, permission_id)
select r.id, p.id
from gestor.roles r
join gestor.permissions p on p.code = 'customers.read_all'
where r.code = 'OWNER'
  and r.organization_id is not null
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- 2. Regras de acesso por empresa (configuráveis, pendentes do cliente)
-- ---------------------------------------------------------------------------
create table if not exists gestor.organization_access_rules (
  organization_id uuid primary key references gestor.organizations(id) on delete cascade,
  -- null = padrão: OWN quando a empresa tem funeral_assistance ou
  -- telemedicine (Luto), ALL nas demais.
  seller_portfolio_scope text check (seller_portfolio_scope in ('OWN', 'ALL')),
  -- Vendedor com carteira própria vê faturas e cobranças recorrentes dos
  -- próprios clientes (nunca as dos outros).
  seller_sees_own_billing boolean not null default true,
  pending_client boolean not null default true,
  notes text,
  updated_by uuid references gestor.profiles(id),
  updated_at timestamptz not null default timezone('utc', now())
);

comment on table gestor.organization_access_rules is
  'L18: o que o vendedor vê. Valores iniciais sugeridos, PENDENTES DO CLIENTE (pending_client).';

alter table gestor.organization_access_rules enable row level security;
revoke all on table gestor.organization_access_rules from public, anon, authenticated;
grant select, insert, update on table gestor.organization_access_rules to authenticated;
grant all on table gestor.organization_access_rules to service_role;

-- ---------------------------------------------------------------------------
-- 3. Funções de acesso
-- ---------------------------------------------------------------------------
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
  );
$$;

create or replace function gestor_private.can_read_customers(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['customers.read', 'customers.write', 'admin.full']);
$$;
create or replace function gestor_private.can_write_customers(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['customers.write', 'admin.full']);
$$;
create or replace function gestor_private.can_read_sales(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id,
    array['sales.read', 'sales.write', 'customers.read', 'finance.read', 'admin.full']);
$$;
create or replace function gestor_private.can_write_sales(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['sales.write', 'admin.full']);
$$;
create or replace function gestor_private.can_read_contracts(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id,
    array['contracts.read', 'contracts.write', 'customers.read', 'admin.full']);
$$;
create or replace function gestor_private.can_write_contracts(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['contracts.write', 'admin.full']);
$$;
create or replace function gestor_private.can_read_finance(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['finance.read', 'finance.write', 'admin.full']);
$$;
create or replace function gestor_private.can_write_finance(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['finance.write', 'admin.full']);
$$;
create or replace function gestor_private.can_write_catalog(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['settings.write', 'admin.full']);
$$;
create or replace function gestor_private.can_read_telemedicine(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id,
    array['telemedicine.read', 'telemedicine.write', 'admin.full']);
$$;
create or replace function gestor_private.can_write_telemedicine(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['telemedicine.write', 'admin.full'])
    and gestor_private.tenant_has_module(target_organization_id, 'telemedicine');
$$;
create or replace function gestor_private.can_read_integrations(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id,
    array['integrations.read', 'integrations.write', 'admin.full']);
$$;
create or replace function gestor_private.can_write_integrations(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['integrations.write', 'admin.full']);
$$;
create or replace function gestor_private.can_manage_imports(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id, array['imports.manage', 'admin.full']);
$$;
create or replace function gestor_private.can_read_messages(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.has_any_permission(target_organization_id,
    array['notifications.manage', 'integrations.read', 'finance.read', 'admin.full']);
$$;

-- Regra da carteira do vendedor na empresa.
create or replace function gestor_private.access_rules_seller_scope(target_organization_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select r.seller_portfolio_scope from gestor.organization_access_rules r
     where r.organization_id = target_organization_id),
    case when gestor_private.tenant_has_plan_contracts(target_organization_id) then 'OWN' else 'ALL' end
  );
$$;

create or replace function gestor_private.seller_sees_own_billing(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select r.seller_sees_own_billing from gestor.organization_access_rules r
     where r.organization_id = target_organization_id),
    true
  );
$$;

-- ALL (vê a carteira inteira), TEAM (supervisor), OWN (vendedor) ou NONE.
-- Vê tudo: servidor, administrador, customers.read_all, gestor comercial
-- (team.write), financeiro e atendimento (assistance.read/telemedicine.read),
-- e qualquer membro quando a regra da empresa é ALL.
create or replace function gestor_private.portfolio_scope(target_organization_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_role text;
begin
  if target_organization_id is null then
    return 'NONE';
  end if;
  if coalesce(auth.role(), '') = 'service_role' then
    return 'ALL';
  end if;
  if auth.uid() is null or not gestor_private.is_active_member(target_organization_id) then
    return 'NONE';
  end if;
  if gestor_private.has_any_permission(target_organization_id, array[
    'admin.full', 'customers.read_all', 'team.write', 'finance.read', 'finance.write',
    'assistance.read', 'telemedicine.read'
  ]) then
    return 'ALL';
  end if;
  if gestor_private.access_rules_seller_scope(target_organization_id) = 'ALL' then
    return 'ALL';
  end if;
  v_me := gestor_private.current_seller_id(target_organization_id);
  if v_me is null then
    return 'NONE';
  end if;
  select s.team_role into v_role from gestor.sellers s where s.id = v_me;
  return case when v_role = 'SUPERVISOR' then 'TEAM' else 'OWN' end;
end;
$$;

create or replace function gestor_private.portfolio_seller_visible(
  target_organization_id uuid,
  target_seller_id uuid,
  v_scope text,
  v_me uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select v_scope = 'ALL'
    or (
      v_scope in ('OWN', 'TEAM')
      and target_seller_id is not null
      and v_me is not null
      and (
        target_seller_id = v_me
        or (
          v_scope = 'TEAM'
          and exists (
            select 1 from gestor.sellers s
            where s.id = target_seller_id
              and s.organization_id = target_organization_id
              and s.supervisor_seller_id = v_me
          )
        )
      )
    );
$$;

create or replace function gestor_private.portfolio_can_see_seller(target_organization_id uuid, target_seller_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope text := gestor_private.portfolio_scope(target_organization_id);
begin
  if v_scope = 'ALL' then
    return true;
  end if;
  if v_scope = 'NONE' then
    return false;
  end if;
  return gestor_private.portfolio_seller_visible(
    target_organization_id, target_seller_id, v_scope, gestor_private.current_seller_id(target_organization_id)
  );
end;
$$;

-- Família da carteira: conta do cliente com o vendedor responsável ou pedido
-- vendido por ele (ou pela equipe, no caso do supervisor).
create or replace function gestor_private.portfolio_can_see_household(target_organization_id uuid, target_household_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope text := gestor_private.portfolio_scope(target_organization_id);
  v_me uuid;
begin
  if v_scope = 'ALL' then
    return true;
  end if;
  if v_scope = 'NONE' or target_household_id is null then
    return false;
  end if;
  v_me := gestor_private.current_seller_id(target_organization_id);
  return exists (
      select 1 from gestor.customer_accounts ca
      where ca.organization_id = target_organization_id
        and ca.household_id = target_household_id
        and gestor_private.portfolio_seller_visible(target_organization_id, ca.owner_seller_id, v_scope, v_me)
    )
    or exists (
      select 1 from gestor.orders o
      where o.organization_id = target_organization_id
        and o.household_id = target_household_id
        and gestor_private.portfolio_seller_visible(target_organization_id, o.seller_id, v_scope, v_me)
    );
end;
$$;

create or replace function gestor_private.portfolio_can_see_person(target_organization_id uuid, target_person_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if gestor_private.portfolio_scope(target_organization_id) = 'ALL' then
    return true;
  end if;
  return exists (
    select 1
    from gestor.household_members hm
    join gestor.households h on h.id = hm.household_id
    where hm.person_id = target_person_id
      and h.organization_id = target_organization_id
      and gestor_private.portfolio_can_see_household(target_organization_id, h.id)
  );
end;
$$;

-- Faturas e cobrança recorrente: financeiro vê tudo; quem lê clientes vê as
-- da própria carteira quando a regra seller_sees_own_billing deixa.
create or replace function gestor_private.can_read_billing_of_household(target_organization_id uuid, target_household_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.can_read_finance(target_organization_id)
    or (
      gestor_private.can_read_customers(target_organization_id)
      and gestor_private.seller_sees_own_billing(target_organization_id)
      and gestor_private.portfolio_can_see_household(target_organization_id, target_household_id)
    );
$$;

-- ---------------------------------------------------------------------------
-- 4. Sessão de suporte da plataforma
-- ---------------------------------------------------------------------------
-- A tabela gestor.platform_support_sessions já existia (202609200001), sem
-- função. Agora a sessão só nasce pelo comando (com motivo, prazo e
-- auditoria) e é ela que libera a leitura de dados de negócio da empresa.
-- Aprovação pela empresa (approved_by_tenant_profile_id) fica PENDENTE DO
-- DONO: por enquanto a sessão vale sem aprovação, mas fica visível para os
-- membros da empresa (support_sessions_platform_read).
create or replace function gestor_private.platform_support_can_read(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select target_organization_id is not null
    and auth.uid() is not null
    and exists (
      select 1
      from gestor.platform_support_sessions s
      join gestor.platform_members pm on pm.id = s.platform_member_id
      join gestor.platform_tenants t on t.id = s.tenant_id
      where pm.profile_id = auth.uid()
        and pm.status = 'ACTIVE'
        and t.organization_id = target_organization_id
        and s.status = 'ACTIVE'
        and s.revoked_at is null
        and coalesce(s.starts_at, s.created_at) <= now()
        and s.expires_at > now()
        and 'READ' = any(s.scope)
    );
$$;

create or replace function gestor.command_open_support_session(input jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(input->>'reason'), '');
  v_minutes integer;
  v_tenant gestor.platform_tenants%rowtype;
  v_member gestor.platform_members%rowtype;
  v_session gestor.platform_support_sessions%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'Entre com a conta da equipe da plataforma.';
  end if;

  select pm.* into v_member
  from gestor.platform_members pm
  where pm.profile_id = auth.uid()
    and pm.status = 'ACTIVE'
    and pm.role in ('PLATFORM_OWNER', 'PLATFORM_ADMIN', 'SUPPORT')
  order by case pm.role when 'PLATFORM_OWNER' then 1 when 'PLATFORM_ADMIN' then 2 else 3 end
  limit 1;
  if v_member.id is null then
    raise exception using errcode = '42501', message = 'Só a equipe de suporte da plataforma abre sessão de suporte.';
  end if;

  if v_reason is null or char_length(v_reason) < 10 or char_length(v_reason) > 500 then
    raise exception using errcode = '22023', message = 'Informe o motivo da sessão de suporte (10 a 500 letras).';
  end if;

  begin
    v_minutes := coalesce(nullif(input->>'durationMinutes', '')::integer, 60);
  exception when others then
    raise exception using errcode = '22023', message = 'Duração inválida.';
  end;
  if v_minutes < 5 or v_minutes > 240 then
    raise exception using errcode = '22023', message = 'A sessão de suporte dura de 5 a 240 minutos.';
  end if;

  if nullif(input->>'organizationId', '') is not null then
    if (input->>'organizationId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception using errcode = '22023', message = 'Empresa inválida.';
    end if;
    select t.* into v_tenant from gestor.platform_tenants t
    where t.organization_id = (input->>'organizationId')::uuid;
  else
    select t.* into v_tenant from gestor.platform_tenants t
    where lower(t.slug::text) = lower(nullif(btrim(input->>'tenantSlug'), ''));
  end if;
  if v_tenant.id is null then
    raise exception using errcode = 'P0002', message = 'Empresa não encontrada.';
  end if;

  -- Fecha a sessão aberta anterior da mesma pessoa na mesma empresa.
  update gestor.platform_support_sessions s
  set status = 'REVOKED',
      revoked_at = timezone('utc', now()),
      revoked_reason = 'Substituída por nova sessão.'
  where s.platform_member_id = v_member.id
    and s.tenant_id = v_tenant.id
    and s.status = 'ACTIVE'
    and s.revoked_at is null;

  insert into gestor.platform_support_sessions (
    platform_member_id, tenant_id, reason, scope, status, starts_at, expires_at
  ) values (
    v_member.id, v_tenant.id, v_reason, array['READ'], 'ACTIVE',
    now(), now() + make_interval(mins => v_minutes)
  )
  returning * into v_session;

  insert into gestor.platform_support_actions (
    support_session_id, tenant_id, organization_id, action_type, target_type, target_id,
    reason, request_snapshot, success, performed_by
  ) values (
    v_session.id, v_tenant.id, v_tenant.organization_id, 'IMPERSONATE_READONLY',
    'platform_support_session', v_session.id::text, v_reason,
    jsonb_build_object('durationMinutes', v_minutes, 'scope', v_session.scope), true, auth.uid()
  );

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_tenant.organization_id, auth.uid(), 'COMMAND', 'platform_support_sessions', v_session.id::text,
    'INSERT',
    jsonb_build_object('status', v_session.status, 'expiresAt', v_session.expires_at, 'scope', v_session.scope),
    jsonb_build_object('reason', v_reason, 'platformRole', v_member.role)
  );

  return jsonb_build_object(
    'sessionId', v_session.id,
    'organizationId', v_tenant.organization_id,
    'expiresAt', v_session.expires_at,
    'scope', v_session.scope
  );
end;
$$;

create or replace function gestor.command_close_support_session(input jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_session gestor.platform_support_sessions%rowtype;
  v_org uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'Entre com a conta da equipe da plataforma.';
  end if;
  if coalesce(input->>'sessionId', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception using errcode = '22023', message = 'Sessão inválida.';
  end if;

  select s.* into v_session
  from gestor.platform_support_sessions s
  join gestor.platform_members pm on pm.id = s.platform_member_id
  where s.id = (input->>'sessionId')::uuid
    and (pm.profile_id = auth.uid() or gestor_private.is_platform_member(array['PLATFORM_OWNER']))
  for update of s;
  if v_session.id is null then
    raise exception using errcode = 'P0002', message = 'Sessão de suporte não encontrada.';
  end if;

  update gestor.platform_support_sessions
  set status = 'REVOKED',
      revoked_at = coalesce(revoked_at, timezone('utc', now())),
      revoked_reason = coalesce(nullif(btrim(input->>'reason'), ''), 'Encerrada pela equipe de suporte.')
  where id = v_session.id;

  select t.organization_id into v_org from gestor.platform_tenants t where t.id = v_session.tenant_id;
  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, old_data, new_data, metadata
  ) values (
    v_org, auth.uid(), 'COMMAND', 'platform_support_sessions', v_session.id::text, 'STATE_TRANSITION',
    jsonb_build_object('status', v_session.status), jsonb_build_object('status', 'REVOKED'), '{}'::jsonb
  );

  return jsonb_build_object('sessionId', v_session.id, 'status', 'REVOKED');
end;
$$;

-- Sessão só pelo comando (registra motivo, prazo e auditoria).
drop policy if exists support_sessions_platform_create on gestor.platform_support_sessions;

-- ---------------------------------------------------------------------------
-- 5. Cadastro manual de família: SECURITY DEFINER
-- ---------------------------------------------------------------------------
-- Era a única função com escrita que rodava com o papel de quem chama
-- (SECURITY INVOKER) e dependia da RLS de "qualquer membro grava". Ela já
-- confere customers.write na empresa do pedido e só usa nomes qualificados.
alter function gestor.create_manual_customer_family(jsonb) security definer;
alter function gestor.create_manual_customer_family(jsonb) set search_path = '';

-- ---------------------------------------------------------------------------
-- 6. Políticas por cargo
-- ---------------------------------------------------------------------------
-- Cada linha: tabela, leitura (USING), inclusão (WITH CHECK), alteração
-- (USING; o WITH CHECK é a regra de inclusão) e exclusão. null = sem
-- política (só o servidor). {SUP} = leitura pela equipe da plataforma com
-- sessão de suporte. As políticas permissivas antigas da tabela são trocadas;
-- as restritivas (guarda de módulo do Flow) não são tocadas.
do $$
declare
  v record;
  v_pol record;
  c_sup constant text := 'gestor_private.platform_support_can_read(organization_id)';
  v_sel text;
  v_ins text;
  v_upd text;
  v_del text;
begin
  for v in
    select * from (values
      -- Clientes
      ('people',
        '(gestor_private.can_read_customers(organization_id) and gestor_private.portfolio_can_see_person(organization_id, id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)',
        'gestor_private.can_write_customers(organization_id) and gestor_private.portfolio_can_see_person(organization_id, id)',
        null),
      ('households',
        '(gestor_private.can_read_customers(organization_id) and gestor_private.portfolio_can_see_household(organization_id, id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)',
        'gestor_private.can_write_customers(organization_id) and gestor_private.portfolio_can_see_household(organization_id, id)',
        null),
      ('household_members',
        'exists (select 1 from gestor.households h where h.id = household_id
           and ((gestor_private.can_read_customers(h.organization_id) and gestor_private.portfolio_can_see_household(h.organization_id, h.id))
             or gestor_private.platform_support_can_read(h.organization_id)))',
        'exists (select 1 from gestor.households h join gestor.people p on p.id = person_id
           where h.id = household_id and p.organization_id = h.organization_id
             and gestor_private.can_write_customers(h.organization_id))',
        'exists (select 1 from gestor.households h where h.id = household_id
           and gestor_private.can_write_customers(h.organization_id)
           and gestor_private.portfolio_can_see_household(h.organization_id, h.id))',
        null),
      ('addresses',
        '(gestor_private.can_read_customers(organization_id) and (person_id is null or gestor_private.portfolio_can_see_person(organization_id, person_id))) or {SUP}',
        'gestor_private.can_write_customers(organization_id)',
        'gestor_private.can_write_customers(organization_id)',
        null),
      ('person_contacts',
        '(gestor_private.can_read_customers(organization_id) and gestor_private.portfolio_can_see_person(organization_id, person_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)',
        'gestor_private.can_write_customers(organization_id) and gestor_private.portfolio_can_see_person(organization_id, person_id)',
        null),
      ('privacy_consents',
        '(gestor_private.can_read_customers(organization_id) and gestor_private.portfolio_can_see_person(organization_id, person_id)) or {SUP}',
        null, null, null),
      ('customer_accounts',
        '(gestor_private.can_read_customers(organization_id) and (gestor_private.portfolio_can_see_seller(organization_id, owner_seller_id)
           or gestor_private.portfolio_can_see_household(organization_id, household_id))) or {SUP}',
        'gestor_private.can_write_customers(organization_id)',
        'gestor_private.can_write_customers(organization_id) and (gestor_private.portfolio_can_see_seller(organization_id, owner_seller_id)
           or gestor_private.portfolio_can_see_household(organization_id, household_id))',
        'gestor_private.has_permission(organization_id, ''admin.full'')'),
      ('customer_account_members',
        '(gestor_private.can_read_customers(organization_id) and exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_notes',
        '(gestor_private.can_read_customers(organization_id) and exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_tasks',
        '(gestor_private.can_read_customers(organization_id) and exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_timeline_events',
        '(gestor_private.can_read_customers(organization_id) and exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_relationships',
        '(gestor_private.can_read_customers(organization_id) and exists (select 1 from gestor.customer_accounts ca where ca.id = from_account_id)) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_tags',
        'gestor_private.can_read_customers(organization_id) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_merge_candidates',
        'gestor_private.can_write_customers(organization_id) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_merge_operations',
        'gestor_private.can_write_customers(organization_id) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('custom_field_values',
        'gestor_private.can_read_customers(organization_id) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)'),
      ('customer_tag_assignments',
        'exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id)',
        'exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id and gestor_private.can_write_customers(ca.organization_id))',
        'exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id and gestor_private.can_write_customers(ca.organization_id))',
        'exists (select 1 from gestor.customer_accounts ca where ca.id = customer_account_id and gestor_private.can_write_customers(ca.organization_id))'),
      ('notification_preferences',
        'gestor_private.can_read_customers(organization_id) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''customers.write'', ''notifications.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''customers.write'', ''notifications.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''customers.write'', ''notifications.manage'', ''admin.full''])'),
      ('form_submissions',
        'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_customers(organization_id)', 'gestor_private.can_write_customers(organization_id)', null),
      ('external_references',
        'gestor_private.can_read_integrations(organization_id) or {SUP}',
        null, null, null),

      -- Vendas
      ('sales_intents',
        '(gestor_private.can_read_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)) or {SUP}',
        'gestor_private.can_write_sales(organization_id)',
        'gestor_private.can_write_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)',
        null),
      ('proposals',
        '(gestor_private.can_read_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)) or {SUP}',
        'gestor_private.can_write_sales(organization_id)',
        'gestor_private.can_write_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)',
        null),
      ('proposal_items',
        '(gestor_private.can_read_sales(organization_id) and exists (select 1 from gestor.proposals p where p.id = proposal_id)) or {SUP}',
        'gestor_private.can_write_sales(organization_id)',
        'gestor_private.can_write_sales(organization_id)',
        null),
      ('orders',
        '(gestor_private.can_read_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)) or {SUP}',
        'gestor_private.has_permission(organization_id, ''admin.full'')',
        'gestor_private.has_permission(organization_id, ''admin.full'')',
        null),
      ('order_items',
        '(gestor_private.can_read_sales(organization_id) and exists (select 1 from gestor.orders o where o.id = order_id)) or {SUP}',
        'gestor_private.has_permission(organization_id, ''admin.full'')',
        'gestor_private.has_permission(organization_id, ''admin.full'')',
        null),
      ('sales_attributions',
        '(gestor_private.can_read_sales(organization_id) and gestor_private.portfolio_can_see_seller(organization_id, seller_id)) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''commission.write'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''commission.write'', ''admin.full''])',
        null),

      -- Catálogo (o vendedor vê os planos; só configuração grava)
      ('products', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('product_versions', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('benefits', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('offers', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('offer_items', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('pricing_rules', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('pricing_components', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.can_write_catalog(organization_id)', 'gestor_private.can_write_catalog(organization_id)', null),
      ('product_version_benefits',
        'exists (select 1 from gestor.product_versions pv where pv.id = product_version_id)',
        'exists (select 1 from gestor.product_versions pv where pv.id = product_version_id and gestor_private.can_write_catalog(pv.organization_id))',
        'exists (select 1 from gestor.product_versions pv where pv.id = product_version_id and gestor_private.can_write_catalog(pv.organization_id))',
        null),
      ('units', 'gestor_private.is_active_member(organization_id)',
        'gestor_private.has_permission(organization_id, ''admin.full'')', 'gestor_private.has_permission(organization_id, ''admin.full'')', null),
      ('document_templates', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''documents.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''documents.manage'', ''admin.full''])', null),
      ('number_sequences', 'gestor_private.has_permission(organization_id, ''admin.full'')', null, null, null),
      ('commission_rules',
        'gestor_private.has_any_permission(organization_id, array[''commission.read'', ''commission.write'', ''team.write'', ''admin.full'']) or {SUP}',
        null, null, null),
      ('commission_plan_rules',
        'gestor_private.has_any_permission(organization_id, array[''commission.read'', ''commission.write'', ''team.write'', ''admin.full'']) or {SUP}',
        null, null, null),

      -- Contratos, assinaturas e documentos
      ('contracts',
        '(gestor_private.can_read_contracts(organization_id) and gestor_private.portfolio_can_see_household(organization_id, household_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)',
        'gestor_private.can_write_contracts(organization_id)',
        null),
      ('contract_parties',
        '(gestor_private.can_read_contracts(organization_id) and exists (select 1 from gestor.contracts c where c.id = contract_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', null),
      ('contract_documents',
        '(gestor_private.has_any_permission(organization_id, array[''contracts.read'', ''contracts.write'', ''documents.manage'', ''admin.full''])
           and exists (select 1 from gestor.contracts c where c.id = contract_id)) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''contracts.write'', ''documents.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''contracts.write'', ''documents.manage'', ''admin.full''])',
        null),
      ('subscriptions',
        '(gestor_private.can_read_contracts(organization_id) and gestor_private.portfolio_can_see_household(organization_id, household_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', null),
      ('subscription_members',
        '(gestor_private.can_read_contracts(organization_id) and exists (select 1 from gestor.subscriptions s where s.id = subscription_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', null),
      ('funeral_coverages',
        '(gestor_private.can_read_contracts(organization_id) and exists (select 1 from gestor.subscriptions s where s.id = subscription_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id) and gestor_private.tenant_has_module(organization_id, ''funeral_assistance'')',
        'gestor_private.can_write_contracts(organization_id)', null),
      ('signature_envelopes',
        '(gestor_private.can_read_contracts(organization_id) and exists (select 1 from gestor.contracts c where c.id = contract_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', null),
      ('signature_signers',
        '(gestor_private.can_read_contracts(organization_id) and exists (select 1 from gestor.signature_envelopes e where e.id = envelope_id)) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', null),
      ('uploaded_files',
        'gestor_private.has_any_permission(organization_id, array[''documents.manage'', ''contracts.write'', ''finance.read'', ''assistance.read'', ''imports.manage'', ''admin.full''])
           or (created_by = (select auth.uid()) and gestor_private.is_active_member(organization_id)) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''documents.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''documents.manage'', ''admin.full''])',
        null),
      ('document_render_jobs',
        'gestor_private.can_read_contracts(organization_id) or {SUP}',
        'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)', 'gestor_private.can_write_contracts(organization_id)'),
      ('document_template_approvals',
        'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''contracts.write'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''contracts.write'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''contracts.write'', ''admin.full''])'),

      -- Saúde (telemedicina)
      ('telemedicine_enrollments',
        'gestor_private.can_read_telemedicine(organization_id) or {SUP}',
        'gestor_private.can_write_telemedicine(organization_id)', 'gestor_private.can_write_telemedicine(organization_id)', null),
      ('telemedicine_provisioning_events',
        'gestor_private.can_read_telemedicine(organization_id) or {SUP}', null, null, null),

      -- Financeiro
      ('invoices',
        'gestor_private.can_read_billing_of_household(organization_id, household_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('invoice_items',
        'gestor_private.can_read_finance(organization_id) or exists (select 1 from gestor.invoices i where i.id = invoice_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('billing_agreements',
        'gestor_private.can_read_billing_of_household(organization_id, household_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('billing_agreement_schedules',
        'gestor_private.can_read_finance(organization_id) or exists (select 1 from gestor.billing_agreements b where b.id = billing_agreement_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('billing_components',
        'gestor_private.can_read_finance(organization_id) or exists (select 1 from gestor.billing_agreements b where b.id = billing_agreement_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('receivable_obligations',
        'gestor_private.can_read_finance(organization_id) or exists (select 1 from gestor.billing_agreements b where b.id = billing_agreement_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('billing_schedules', 'gestor_private.can_read_finance(organization_id) or {SUP}', null, null, null),
      ('payables', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('cash_entries', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('financial_accounts', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('reconciliation_items', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('settlements', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('charges', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.has_permission(organization_id, ''finance.write'')', 'gestor_private.has_permission(organization_id, ''finance.write'')', null),
      ('refunds', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.has_permission(organization_id, ''finance.write'')', 'gestor_private.has_permission(organization_id, ''finance.write'')', null),
      ('charge_split_allocations', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.has_permission(organization_id, ''finance.write'')', 'gestor_private.has_permission(organization_id, ''finance.write'')', null),
      ('split_rules',
        'gestor_private.has_any_permission(organization_id, array[''finance.read'', ''finance.write'', ''commission.write'', ''admin.full'']) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('split_rule_items',
        'gestor_private.has_any_permission(organization_id, array[''finance.read'', ''finance.write'', ''commission.write'', ''admin.full'']) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', null),
      ('payment_allocations', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('receivable_adjustments', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('renegotiations', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('renegotiation_obligations',
        'exists (select 1 from gestor.renegotiations r where r.id = renegotiation_id)', null, null, null),
      ('settlement_quotes', 'gestor_private.can_read_finance(organization_id) or {SUP}',
        'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)', 'gestor_private.can_write_finance(organization_id)'),
      ('plan_billing_rules', 'gestor_private.is_active_member(organization_id) or {SUP}', null, null, null),
      ('plan_price_adjustments', 'gestor_private.can_read_finance(organization_id) or {SUP}', null, null, null),
      ('plan_collection_dispatches', 'gestor_private.can_read_finance(organization_id) or {SUP}', null, null, null),
      ('plan_offline_payments', 'gestor_private.can_read_finance(organization_id) or {SUP}', null, null, null),
      ('collection_cadence_settings', 'gestor_private.is_active_member(organization_id) or {SUP}', null, null, null),
      ('collection_dispatches', 'gestor_private.can_read_finance(organization_id) or {SUP}', null, null, null),
      ('payment_portal_subjects',
        'gestor_private.has_any_permission(organization_id, array[''public_payment.manage'', ''finance.read'']) or {SUP}',
        null, null, null),
      ('asaas_webhook_events',
        'gestor_private.has_any_permission(organization_id, array[''integrations.read'', ''integrations.write'', ''finance.read'', ''admin.full'']) or {SUP}',
        null, null, null),

      -- Integração: fila e eventos só pelo servidor
      ('integration_inbox', 'gestor_private.can_read_integrations(organization_id) or {SUP}', null, null, null),
      ('integration_outbox', 'gestor_private.can_read_integrations(organization_id) or {SUP}', null, null, null),
      ('dead_letter_events', 'gestor_private.can_read_integrations(organization_id) or {SUP}', null, null, null),
      ('idempotency_keys', null, null, null, null),
      ('integration_connections', 'gestor_private.can_read_integrations(organization_id) or {SUP}',
        'gestor_private.can_write_integrations(organization_id)', 'gestor_private.can_write_integrations(organization_id)', null),
      ('operational_issues', 'gestor_private.is_active_member(organization_id) or {SUP}',
        null, 'gestor_private.can_write_integrations(organization_id)', null),

      -- Mensagens e fluxos
      ('notification_messages', 'gestor_private.can_read_messages(organization_id) or {SUP}', null, null, null),
      ('notification_attempts', 'gestor_private.can_read_messages(organization_id) or {SUP}', null, null, null),
      ('workflow_instances', 'gestor_private.is_active_member(organization_id) or {SUP}',
        'gestor_private.has_any_permission(organization_id, array[''workflows.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''workflows.manage'', ''admin.full''])',
        'gestor_private.has_any_permission(organization_id, array[''workflows.manage'', ''admin.full''])'),
      ('workflow_events', 'gestor_private.is_active_member(organization_id) or {SUP}', null, null, null),
      ('workflow_action_runs', 'gestor_private.is_active_member(organization_id) or {SUP}', null, null, null),

      -- Importação (planilha inteira da carteira)
      ('imports', 'gestor_private.can_manage_imports(organization_id) or {SUP}',
        'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)'),
      ('import_jobs', 'gestor_private.can_manage_imports(organization_id) or {SUP}',
        'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)'),
      ('import_rows', 'gestor_private.can_manage_imports(organization_id) or {SUP}',
        'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)', 'gestor_private.can_manage_imports(organization_id)'),
      ('import_dry_runs', 'gestor_private.can_manage_imports(organization_id) or {SUP}', null, null, null),
      ('import_rollback_entries', 'gestor_private.can_manage_imports(organization_id) or {SUP}', null, null, null),
      ('import_row_results', 'exists (select 1 from gestor.imports i where i.id = import_id)', null, null, null),
      ('luto_portfolio_imports', 'gestor_private.can_manage_imports(organization_id) or {SUP}', null, null, null),
      ('luto_portfolio_import_links', 'gestor_private.can_manage_imports(organization_id) or {SUP}', null, null, null),

      -- Regras de acesso (nova)
      ('organization_access_rules', 'gestor_private.is_active_member(organization_id)',
        'gestor_private.has_permission(organization_id, ''admin.full'')', 'gestor_private.has_permission(organization_id, ''admin.full'')', null)
    ) as t(tbl, sel, ins, upd, del)
  loop
    for v_pol in
      select p.policyname from pg_policies p
      where p.schemaname = 'gestor' and p.tablename = v.tbl and p.permissive = 'PERMISSIVE'
    loop
      execute format('drop policy %I on gestor.%I', v_pol.policyname, v.tbl);
    end loop;
    execute format('alter table gestor.%I enable row level security', v.tbl);

    v_sel := replace(v.sel, '{SUP}', c_sup);
    v_ins := v.ins;
    v_upd := v.upd;
    v_del := v.del;
    if v_sel is not null then
      execute format('create policy papel_select on gestor.%I for select to authenticated using (%s)', v.tbl, v_sel);
    end if;
    if v_ins is not null then
      execute format('create policy papel_insert on gestor.%I for insert to authenticated with check (%s)', v.tbl, v_ins);
    end if;
    if v_upd is not null then
      execute format('create policy papel_update on gestor.%I for update to authenticated using (%s) with check (%s)',
        v.tbl, v_upd, coalesce(v_ins, v_upd));
    end if;
    if v_del is not null then
      execute format('create policy papel_delete on gestor.%I for delete to authenticated using (%s)', v.tbl, v_del);
    end if;
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Chave de idempotência única por empresa
-- ---------------------------------------------------------------------------
-- Antes: unique (scope, idempotency_key), sem organization_id. Os escopos do
-- Flow (asset:*, receivables:*, rental:*, vehicle_inventory:*) não levam a
-- empresa no nome, então a mesma chave em duas empresas colidia e a leitura
-- não conferia a empresa.
alter table gestor.idempotency_keys drop constraint if exists idempotency_keys_scope_idempotency_key_key;
create unique index if not exists idempotency_keys_org_scope_key_idx
  on gestor.idempotency_keys (organization_id, scope, idempotency_key) nulls not distinct;

-- Empresa do pedido (organizationId do input), ou null se ausente/ inválida.
create or replace function gestor_private.idempotency_request_organization(target_request jsonb)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case
    when coalesce(target_request->>'organizationId', '')
      ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then (target_request->>'organizationId')::uuid
  end;
$$;

-- Parte da versão 202609200021 (search_path da 202610170005). Agora filtra
-- pela empresa do pedido e não devolve resposta guardada de empresa da qual
-- o usuário não é membro.
create or replace function gestor_private.get_idempotent_response(
  target_scope text,
  target_key text,
  target_request jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.idempotency_request_organization(target_request);
  v_row_org uuid;
  stored_hash text;
  stored_response jsonb;
  target_hash text := encode(extensions.digest(target_request::text, 'sha256'), 'hex');
begin
  select k.organization_id, k.request_hash, k.response_body
  into v_row_org, stored_hash, stored_response
  from gestor.idempotency_keys k
  where k.scope = target_scope
    and k.idempotency_key = target_key
    and (v_org is null or k.organization_id = v_org)
    and (k.expires_at is null or k.expires_at > timezone('utc', now()))
  order by k.created_at desc
  limit 1;

  if stored_hash is null then
    return null;
  end if;

  if v_row_org is not null
     and auth.uid() is not null
     and coalesce(auth.role(), '') <> 'service_role'
     and not gestor_private.is_active_member(v_row_org) then
    raise exception using errcode = '42501', message = 'idempotency key belongs to another organization';
  end if;

  if stored_hash <> target_hash then
    raise exception 'idempotency key reused with a different request';
  end if;

  return stored_response;
end;
$$;

create or replace function gestor_private.save_idempotent_response(
  target_organization_id uuid,
  target_scope text,
  target_key text,
  target_request jsonb,
  target_response jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into gestor.idempotency_keys (
    organization_id,
    scope,
    idempotency_key,
    request_hash,
    response_status,
    response_body,
    expires_at
  )
  values (
    target_organization_id,
    target_scope,
    target_key,
    encode(extensions.digest(target_request::text, 'sha256'), 'hex'),
    200,
    target_response,
    timezone('utc', now()) + interval '7 days'
  )
  on conflict (organization_id, scope, idempotency_key) do update
  set response_body = excluded.response_body,
      response_status = excluded.response_status,
      expires_at = excluded.expires_at
  where gestor.idempotency_keys.request_hash = excluded.request_hash;

  if not found then
    raise exception 'idempotency key reused with a different request';
  end if;
end;
$$;

-- Parte da versão 202610170018.
create or replace function gestor_private.vehicle_rental_begin_idempotent(
  target_scope text,
  target_key text,
  target_request jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.idempotency_request_organization(target_request);
  v_hash text;
  v_response jsonb;
begin
  if target_key is null or length(target_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(target_scope || ':' || target_key, 0));

  select k.request_hash, k.response_body
  into v_hash, v_response
  from gestor.idempotency_keys k
  where k.scope = target_scope
    and k.idempotency_key = target_key
    and (v_org is null or k.organization_id = v_org)
    and (k.expires_at is null or k.expires_at > timezone('utc', now()))
  order by k.created_at desc
  limit 1;
  if not found then return null; end if;
  if v_hash is distinct from md5(target_request::text) then
    raise exception 'idempotency key reused with a different request';
  end if;
  return v_response;
end;
$$;

create or replace function gestor_private.vehicle_rental_save_idempotent(
  target_organization_id uuid,
  target_scope text,
  target_key text,
  target_request jsonb,
  target_response jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into gestor.idempotency_keys (
    organization_id, scope, idempotency_key, request_hash, response_status,
    response_body, expires_at
  ) values (
    target_organization_id, target_scope, target_key, md5(target_request::text), 200,
    target_response, timezone('utc', now()) + interval '7 days'
  )
  on conflict (organization_id, scope, idempotency_key) do update
  set request_hash = excluded.request_hash,
      response_body = excluded.response_body,
      response_status = excluded.response_status,
      expires_at = excluded.expires_at
  where gestor.idempotency_keys.request_hash = excluded.request_hash
     or gestor.idempotency_keys.expires_at <= timezone('utc', now());
  if not found then
    raise exception 'idempotency key reused with a different request';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Acesso às funções novas
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.has_any_permission(uuid, text[]) from public, anon;
revoke all on function gestor_private.can_read_customers(uuid) from public, anon;
revoke all on function gestor_private.can_write_customers(uuid) from public, anon;
revoke all on function gestor_private.can_read_sales(uuid) from public, anon;
revoke all on function gestor_private.can_write_sales(uuid) from public, anon;
revoke all on function gestor_private.can_read_contracts(uuid) from public, anon;
revoke all on function gestor_private.can_write_contracts(uuid) from public, anon;
revoke all on function gestor_private.can_read_finance(uuid) from public, anon;
revoke all on function gestor_private.can_write_finance(uuid) from public, anon;
revoke all on function gestor_private.can_write_catalog(uuid) from public, anon;
revoke all on function gestor_private.can_read_telemedicine(uuid) from public, anon;
revoke all on function gestor_private.can_write_telemedicine(uuid) from public, anon;
revoke all on function gestor_private.can_read_integrations(uuid) from public, anon;
revoke all on function gestor_private.can_write_integrations(uuid) from public, anon;
revoke all on function gestor_private.can_manage_imports(uuid) from public, anon;
revoke all on function gestor_private.can_read_messages(uuid) from public, anon;
revoke all on function gestor_private.access_rules_seller_scope(uuid) from public, anon;
revoke all on function gestor_private.seller_sees_own_billing(uuid) from public, anon;
revoke all on function gestor_private.portfolio_scope(uuid) from public, anon;
revoke all on function gestor_private.portfolio_seller_visible(uuid, uuid, text, uuid) from public, anon;
revoke all on function gestor_private.portfolio_can_see_seller(uuid, uuid) from public, anon;
revoke all on function gestor_private.portfolio_can_see_household(uuid, uuid) from public, anon;
revoke all on function gestor_private.portfolio_can_see_person(uuid, uuid) from public, anon;
revoke all on function gestor_private.can_read_billing_of_household(uuid, uuid) from public, anon;
revoke all on function gestor_private.platform_support_can_read(uuid) from public, anon;
revoke all on function gestor_private.idempotency_request_organization(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_open_support_session(jsonb) from public, anon;
revoke all on function gestor.command_close_support_session(jsonb) from public, anon;

grant execute on function gestor_private.has_any_permission(uuid, text[]) to authenticated, service_role;
grant execute on function gestor_private.can_read_customers(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_customers(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_sales(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_sales(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_contracts(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_contracts(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_finance(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_finance(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_catalog(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_telemedicine(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_telemedicine(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_integrations(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_integrations(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_manage_imports(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_messages(uuid) to authenticated, service_role;
grant execute on function gestor_private.access_rules_seller_scope(uuid) to authenticated, service_role;
grant execute on function gestor_private.seller_sees_own_billing(uuid) to authenticated, service_role;
grant execute on function gestor_private.portfolio_scope(uuid) to authenticated, service_role;
grant execute on function gestor_private.portfolio_seller_visible(uuid, uuid, text, uuid) to authenticated, service_role;
grant execute on function gestor_private.portfolio_can_see_seller(uuid, uuid) to authenticated, service_role;
grant execute on function gestor_private.portfolio_can_see_household(uuid, uuid) to authenticated, service_role;
grant execute on function gestor_private.portfolio_can_see_person(uuid, uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_billing_of_household(uuid, uuid) to authenticated, service_role;
grant execute on function gestor_private.platform_support_can_read(uuid) to authenticated, service_role;
grant execute on function gestor_private.idempotency_request_organization(jsonb) to service_role;
grant execute on function gestor.command_open_support_session(jsonb) to authenticated, service_role;
grant execute on function gestor.command_close_support_session(jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 9. Padrão do Supabase para objetos novos (pg_default_acl)
-- ---------------------------------------------------------------------------
-- Vale para o que for criado daqui em diante pelo dono das migrations
-- (postgres). Toda tabela, view, sequência ou função nova em public precisa
-- de grant explícito para authenticated (e nunca para anon, salvo o que for
-- público de propósito). service_role continua com acesso.
alter default privileges in schema gestor revoke all on tables from anon, authenticated;
alter default privileges in schema gestor revoke all on sequences from anon, authenticated;
alter default privileges in schema gestor revoke all on functions from anon, authenticated;
-- O EXECUTE para PUBLIC em função nova é padrão global do Postgres (não dá
-- para tirar só do schema gestor). Revogar globalmente atingiria também o
-- pgTAP do `supabase test db` e as funções gestor_private.* das outras frentes, então
-- fica como está: cada migration continua revogando de public e anon.
alter default privileges in schema gestor grant all on tables to service_role;
alter default privileges in schema gestor grant all on sequences to service_role;
alter default privileges in schema gestor grant execute on functions to service_role;

commit;

reset search_path;
