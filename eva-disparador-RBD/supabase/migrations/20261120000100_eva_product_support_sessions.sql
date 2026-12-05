-- eva_product_support_sessions_20261120 (rebase do #600): modo suporte auditado nas instâncias do registro.
--
-- Quem atende (product.<code>.support ou .manage na operadora) entra numa instância de
-- cliente só por uma sessão de suporte:
-- * motivo obrigatório (mín. 10 caracteres), chamado opcional, validade de 5 a 240 minutos;
-- * escopo 'read' começa na hora; escopo 'operate' (alterar dados do cliente) fica
--   'requested' até um admin da empresa cliente aprovar;
-- * a sessão vence sozinha (expires_at é conferido a cada leitura; não há agendador);
-- * quem atende, o gestor ou o admin do cliente encerram a qualquer momento;
-- * cada passo, e cada ação registrada pelo produto, entra em eva_product_tenant_events.
-- Instância encerrada ou desligada não recebe sessão nova.
--
-- eva_product_tenant_access_for_actor passa a devolver a sessão de suporte ativa, para o
-- produto (Edge Function com service_role) saber que é suporte e com qual escopo.
--
-- SECURITY DEFINER (justificativa): o authenticated não tem USAGE no schema private, onde
-- ficam o registro e as sessões; cada RPC confere capacidade (support/manage na operadora)
-- ou admin da empresa cliente antes de ler ou gravar; search_path vazio; GRANT só
-- authenticated (e service_role onde o produto chama).
-- Não toca segredos, Edge Functions nem provedores.

begin;

create table if not exists private.eva_product_support_sessions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references private.eva_product_tenants(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  support_user_id uuid not null references auth.users(id) on delete restrict,
  scope text not null check (scope in ('read', 'operate')),
  status text not null check (status in ('requested', 'active', 'ended', 'rejected')),
  reason text not null check (char_length(btrim(reason)) between 10 and 500),
  ticket_ref text check (char_length(ticket_ref) between 1 and 120),
  duration_minutes integer not null check (duration_minutes between 5 and 240),
  requested_at timestamptz not null default clock_timestamp(),
  started_at timestamptz,
  expires_at timestamptz,
  approved_by uuid references auth.users(id) on delete set null,
  ended_at timestamptz,
  ended_by uuid references auth.users(id) on delete set null,
  end_reason text,
  check (status <> 'active' or (started_at is not null and expires_at is not null)),
  check (expires_at is null or expires_at <= started_at + interval '240 minutes')
);

create index if not exists eva_product_support_sessions_tenant_idx
  on private.eva_product_support_sessions(tenant_id, requested_at desc);
create unique index if not exists eva_product_support_sessions_one_open_uidx
  on private.eva_product_support_sessions(tenant_id, support_user_id)
  where status in ('requested', 'active') and ended_at is null;

alter table private.eva_product_support_sessions enable row level security;
revoke all on table private.eva_product_support_sessions from public, anon, authenticated;
drop policy if exists eva_product_support_sessions_manage_read on private.eva_product_support_sessions;
create policy eva_product_support_sessions_manage_read on private.eva_product_support_sessions
  for select to authenticated
  using (private.eva_product_tenant_can(tenant_id, 'manage', (select auth.uid()))
    or support_user_id = (select auth.uid()));

-- Admin ativo da empresa cliente (quem aprova suporte que altera dados).
create or replace function private.eva_product_tenant_is_client_admin(p_tenant_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and exists (
    select 1
    from private.eva_product_tenants tenant
    join public.crm_empresa_members member
      on member.empresa_id = tenant.client_empresa_id and member.user_id = p_user_id
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where tenant.id = p_tenant_id and member.active and member.role = 'admin' and empresa.active
  );
$$;

create or replace function private.eva_product_support_session_json(p_session_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id,
    'tenantId', s.tenant_id,
    'productCode', product.code,
    'supportUserId', s.support_user_id,
    'scope', s.scope,
    'status', case when s.status = 'active' and s.expires_at <= now() then 'expired' else s.status end,
    'reason', s.reason,
    'ticketRef', s.ticket_ref,
    'durationMinutes', s.duration_minutes,
    'requestedAt', s.requested_at,
    'startedAt', s.started_at,
    'expiresAt', s.expires_at,
    'approvedBy', s.approved_by,
    'endedAt', s.ended_at,
    'endReason', s.end_reason
  )
  from private.eva_product_support_sessions s
  join public.eva_products product on product.id = s.product_id
  where s.id = p_session_id;
$$;

-- Sessão de suporte que vale agora para (instância, pessoa). A pessoa precisa continuar
-- com product.<code>.support (ou .manage) na operadora.
create or replace function private.eva_product_support_session_active(p_tenant_id uuid, p_user_id uuid)
returns private.eva_product_support_sessions
language sql
stable
security definer
set search_path = ''
as $$
  select s.*
  from private.eva_product_support_sessions s
  join private.eva_product_tenants tenant on tenant.id = s.tenant_id
  where s.tenant_id = p_tenant_id
    and s.support_user_id = p_user_id
    and s.status = 'active'
    and s.ended_at is null
    and s.expires_at > now()
    -- Produto desligado ou instância fora de pilot/active encerra o acesso do suporte.
    and private.eva_product_tenant_is_open(tenant.id)
    and private.eva_product_tenant_can(p_tenant_id, 'support', p_user_id)
  order by s.started_at desc
  limit 1;
$$;

create or replace function public.eva_product_support_start(
  p_tenant_id uuid,
  p_scope text,
  p_reason text,
  p_minutes integer default 60,
  p_ticket_ref text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_tenant private.eva_product_tenants;
  v_session private.eva_product_support_sessions;
  v_minutes integer := coalesce(p_minutes, 60);
begin
  select * into v_tenant from private.eva_product_tenants where id = p_tenant_id for update;
  if v_tenant.id is null or not private.eva_product_tenant_can(v_tenant.id, 'support', v_user) then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  if not private.eva_product_tenant_is_open(v_tenant.id) then
    raise exception 'eva_product_support_tenant_unavailable' using errcode = '55000';
  end if;
  if p_scope not in ('read', 'operate') then
    raise exception 'eva_product_support_scope_invalid' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 10 then
    raise exception 'eva_product_support_reason_required' using errcode = '22023';
  end if;
  if v_minutes < 5 or v_minutes > 240 then
    raise exception 'eva_product_support_duration_invalid' using errcode = '22023';
  end if;

  -- Uma sessão aberta por pessoa e instância: a anterior (vencida ou não) é encerrada.
  update private.eva_product_support_sessions
  set status = case when status = 'requested' then 'rejected' else 'ended' end,
      ended_at = now(), ended_by = v_user, end_reason = 'Substituída por nova sessão'
  where tenant_id = v_tenant.id and support_user_id = v_user
    and status in ('requested', 'active') and ended_at is null;

  insert into private.eva_product_support_sessions(tenant_id, product_id, support_user_id, scope,
    status, reason, ticket_ref, duration_minutes, started_at, expires_at)
  values (v_tenant.id, v_tenant.product_id, v_user, p_scope,
    case when p_scope = 'read' then 'active' else 'requested' end,
    btrim(p_reason), nullif(btrim(coalesce(p_ticket_ref, '')), ''), v_minutes,
    case when p_scope = 'read' then now() end,
    case when p_scope = 'read' then now() + make_interval(mins => v_minutes) end)
  returning * into v_session;

  perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id,
    case when v_session.status = 'active' then 'support.started' else 'support.requested' end,
    p_reason, null, private.eva_product_support_session_json(v_session.id));
  return private.eva_product_support_session_json(v_session.id);
end;
$$;

create or replace function public.eva_product_support_decide(
  p_session_id uuid,
  p_approve boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_session private.eva_product_support_sessions;
begin
  select * into v_session from private.eva_product_support_sessions where id = p_session_id for update;
  if v_session.id is null or not private.eva_product_tenant_is_client_admin(v_session.tenant_id, v_user) then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  if v_session.status <> 'requested' or v_session.ended_at is not null then
    raise exception 'eva_product_support_not_pending' using errcode = '55000';
  end if;
  if v_session.support_user_id = v_user then
    raise exception 'eva_product_support_self_approval' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;

  if coalesce(p_approve, false) then
    update private.eva_product_support_sessions
    set status = 'active', approved_by = v_user, started_at = now(),
        expires_at = now() + make_interval(mins => duration_minutes)
    where id = v_session.id;
  else
    update private.eva_product_support_sessions
    set status = 'rejected', approved_by = v_user, ended_at = now(), ended_by = v_user,
        end_reason = btrim(p_reason)
    where id = v_session.id;
  end if;

  perform private.eva_product_tenant_audit(v_session.tenant_id, v_session.product_id,
    case when coalesce(p_approve, false) then 'support.approved' else 'support.rejected' end,
    p_reason, null, private.eva_product_support_session_json(v_session.id));
  return private.eva_product_support_session_json(v_session.id);
end;
$$;

create or replace function public.eva_product_support_end(p_session_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_session private.eva_product_support_sessions;
begin
  select * into v_session from private.eva_product_support_sessions where id = p_session_id for update;
  if v_session.id is null or not (
    v_session.support_user_id = v_user
    or private.eva_product_tenant_can(v_session.tenant_id, 'manage', v_user)
    or private.eva_product_tenant_is_client_admin(v_session.tenant_id, v_user)
  ) then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  if v_session.ended_at is not null then
    return private.eva_product_support_session_json(v_session.id);
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;

  update private.eva_product_support_sessions
  set status = case when status = 'requested' then 'rejected' else 'ended' end,
      ended_at = now(), ended_by = v_user, end_reason = btrim(p_reason)
  where id = v_session.id;

  perform private.eva_product_tenant_audit(v_session.tenant_id, v_session.product_id,
    'support.ended', p_reason, null, private.eva_product_support_session_json(v_session.id));
  return private.eva_product_support_session_json(v_session.id);
end;
$$;

-- Sessões de uma instância: gestor da operadora ou admin do cliente (o cliente vê quem
-- entrou na instância dele).
create or replace function public.eva_product_support_sessions(p_tenant_id uuid, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if not (private.eva_product_tenant_can(p_tenant_id, 'manage', v_user)
          or private.eva_product_tenant_is_client_admin(p_tenant_id, v_user)) then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(private.eva_product_support_session_json(s.id) order by s.requested_at desc, s.id)
    from (
      select id, requested_at from private.eva_product_support_sessions
      where tenant_id = p_tenant_id
      order by requested_at desc, id
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) s), '[]'::jsonb);
end;
$$;

-- Sessões abertas da própria pessoa (tela de quem atende).
create or replace function public.eva_my_support_sessions()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(private.eva_product_support_session_json(s.id)
      || jsonb_build_object('tenantName', t.display_name) order by s.requested_at desc, s.id)
    from private.eva_product_support_sessions s
    join private.eva_product_tenants t on t.id = s.tenant_id
    where s.support_user_id = auth.uid()
      and s.ended_at is null
      and s.status in ('requested', 'active')
      and (s.expires_at is null or s.expires_at > now())), '[]'::jsonb);
end;
$$;

-- O produto (ou a própria pessoa) registra o que foi feito durante a sessão.
create or replace function public.eva_product_support_log(
  p_session_id uuid,
  p_action text,
  p_detail jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session private.eva_product_support_sessions;
begin
  select * into v_session from private.eva_product_support_sessions where id = p_session_id;
  if v_session.id is null
     or (coalesce(auth.role(), '') <> 'service_role' and v_session.support_user_id is distinct from auth.uid()) then
    raise exception 'eva_product_support_access_denied' using errcode = '42501';
  end if;
  if private.eva_product_support_session_active(v_session.tenant_id, v_session.support_user_id) is null
     or (private.eva_product_support_session_active(v_session.tenant_id, v_session.support_user_id)).id <> v_session.id then
    raise exception 'eva_product_support_session_inactive' using errcode = '55000';
  end if;
  if coalesce(p_action, '') !~ '^[a-z][a-z0-9_.]{2,80}$' then
    raise exception 'eva_product_support_action_invalid' using errcode = '22023';
  end if;
  perform private.eva_product_tenant_audit(v_session.tenant_id, v_session.product_id,
    'support.action', p_action, null,
    jsonb_build_object('sessionId', v_session.id, 'supportUserId', v_session.support_user_id,
      'scope', v_session.scope, 'action', p_action, 'detail', coalesce(p_detail, '{}'::jsonb)));
end;
$$;

-- Mesma checagem do registro, agora com a sessão de suporte ativa.
create or replace function public.eva_product_tenant_access_for_actor(
  p_actor_user_id uuid,
  p_product_code text,
  p_external_kind text,
  p_external_ref text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
  v_tenant_id uuid;
  v_can_open boolean;
  v_support private.eva_product_support_sessions;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_product_registry_service_only' using errcode = '42501';
  end if;
  v_product := private.eva_product_canonical(p_product_code);
  select t.id into v_tenant_id from private.eva_product_tenants t
  where t.product_id = v_product.id and t.external_kind = p_external_kind and t.external_ref = p_external_ref;
  v_can_open := coalesce(private.eva_product_tenant_can(v_tenant_id, 'open', p_actor_user_id), false);
  v_support := private.eva_product_support_session_active(v_tenant_id, p_actor_user_id);
  return jsonb_build_object(
    'productCode', v_product.code,
    'tenantId', v_tenant_id,
    'canOpen', v_can_open,
    'support', case when v_support.id is not null then jsonb_build_object(
      'sessionId', v_support.id, 'scope', v_support.scope, 'expiresAt', v_support.expires_at) end,
    'tenant', case when v_can_open or v_support.id is not null
      then private.eva_product_tenant_json(v_tenant_id, false) end
  );
end;
$$;

revoke all on function private.eva_product_tenant_is_client_admin(uuid, uuid) from public, anon, authenticated;
revoke all on function private.eva_product_support_session_json(uuid) from public, anon, authenticated;
revoke all on function private.eva_product_support_session_active(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_product_support_start(uuid, text, text, integer, text) from public, anon;
revoke all on function public.eva_product_support_decide(uuid, boolean, text) from public, anon;
revoke all on function public.eva_product_support_end(uuid, text) from public, anon;
revoke all on function public.eva_product_support_sessions(uuid, integer) from public, anon;
revoke all on function public.eva_my_support_sessions() from public, anon;
revoke all on function public.eva_product_tenant_access_for_actor(uuid, text, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_product_support_log(uuid, text, jsonb) from public, anon;
grant execute on function public.eva_product_support_start(uuid, text, text, integer, text) to authenticated;
grant execute on function public.eva_product_support_decide(uuid, boolean, text) to authenticated;
grant execute on function public.eva_product_support_end(uuid, text) to authenticated;
grant execute on function public.eva_product_support_sessions(uuid, integer) to authenticated;
grant execute on function public.eva_my_support_sessions() to authenticated;
grant execute on function public.eva_product_support_log(uuid, text, jsonb) to authenticated, service_role;
grant execute on function public.eva_product_tenant_access_for_actor(uuid, text, text, text) to service_role;

commit;
