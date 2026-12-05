-- eva_active_context_20261120 (rebase do #603): empresa ativa (e instância de produto) guardada no servidor.
--
-- Login único: EVA, GestorFlow, MobiPedidos e Cruzeiro Life usam o mesmo Supabase Auth.
-- Hoje a empresa escolhida no seletor da EVA vive só no navegador (localStorage); um
-- produto aberto em outro domínio não sabe qual empresa a pessoa escolheu. Aqui a escolha
-- vai para private.eva_user_active_context:
-- * public.eva_set_active_context(empresa, instância?) — a pessoa precisa ter acesso à
--   empresa (membro ativo, ou o dono do C-Level); a instância, se vier, precisa abrir para
--   ela (registro central) e ser dessa empresa cliente.
-- * public.eva_active_context() — devolve a escolha só se ainda vale (revalida a cada
--   leitura: membro removido, empresa inativa ou instância desligada voltam vazio).
-- * private.eva_active_empresa_id(usuário) — para funções dos schemas gestor/pedidos.
-- A troca vira evento em private.eva_user_active_context_events (append-only).
--
-- SECURITY DEFINER (justificativa): o authenticated não tem USAGE no schema private, onde
-- fica o contexto; cada RPC só lê/grava a linha do próprio auth.uid() e revalida o acesso
-- à empresa e à instância; search_path vazio; GRANT só authenticated.
-- Não toca segredos, Edge Functions nem provedores. A tela só chama com a flag
-- eva.login_unico_contexto (nasce desligada).

begin;

create table if not exists private.eva_user_active_context (
  user_id uuid primary key references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_tenant_id uuid references private.eva_product_tenants(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_user_active_context_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_tenant_id uuid references private.eva_product_tenants(id) on delete set null,
  previous_empresa_id uuid,
  source text not null check (source ~ '^[a-z][a-z0-9_.-]{1,40}$'),
  occurred_at timestamptz not null default clock_timestamp()
);
create index if not exists eva_user_active_context_events_user_idx
  on private.eva_user_active_context_events(user_id, occurred_at desc);

drop trigger if exists eva_user_active_context_events_append_only on private.eva_user_active_context_events;
create trigger eva_user_active_context_events_append_only
  before update on private.eva_user_active_context_events
  for each row execute function private.eva_product_tenant_events_append_only();

alter table private.eva_user_active_context enable row level security;
alter table private.eva_user_active_context_events enable row level security;
revoke all on table private.eva_user_active_context, private.eva_user_active_context_events
  from public, anon, authenticated;
drop policy if exists eva_user_active_context_self on private.eva_user_active_context;
create policy eva_user_active_context_self on private.eva_user_active_context
  for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists eva_user_active_context_events_self on private.eva_user_active_context_events;
create policy eva_user_active_context_events_self on private.eva_user_active_context_events
  for select to authenticated using (user_id = (select auth.uid()));

-- A escolha guardada, só se ainda vale.
create or replace function private.eva_active_context_valid(p_user_id uuid)
returns private.eva_user_active_context
language sql
stable
security definer
set search_path = ''
as $$
  select ctx.user_id, ctx.empresa_id,
    case when ctx.product_tenant_id is not null
      and private.eva_product_tenant_can(ctx.product_tenant_id, 'open', p_user_id)
      then ctx.product_tenant_id end,
    ctx.updated_at
  from private.eva_user_active_context ctx
  where ctx.user_id = p_user_id
    and private.eva_can_access_single_eva_context(ctx.empresa_id, p_user_id);
$$;

create or replace function private.eva_active_empresa_id(p_user_id uuid default auth.uid())
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select (private.eva_active_context_valid(p_user_id)).empresa_id;
$$;

create or replace function private.eva_active_context_json(p_user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'empresaId', ctx.empresa_id,
    'empresaName', empresa.name,
    'empresaSlug', empresa.slug,
    'productTenantId', ctx.product_tenant_id,
    'productTenant', case when ctx.product_tenant_id is not null
      then private.eva_product_tenant_json(ctx.product_tenant_id, false) end,
    'updatedAt', ctx.updated_at
  )
  from private.eva_active_context_valid(p_user_id) ctx
  join public.crm_empresas empresa on empresa.id = ctx.empresa_id
  where ctx.user_id is not null;
$$;

create or replace function public.eva_set_active_context(
  p_empresa_id uuid,
  p_product_tenant_id uuid default null,
  p_source text default 'eva'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_previous uuid;
  v_source text := lower(coalesce(nullif(btrim(p_source), ''), 'eva'));
begin
  if v_user is null or not private.eva_can_access_single_eva_context(p_empresa_id, v_user) then
    raise exception 'eva_active_context_access_denied' using errcode = '42501';
  end if;
  if p_product_tenant_id is not null and not (
    private.eva_product_tenant_can(p_product_tenant_id, 'open', v_user)
    and exists (select 1 from private.eva_product_tenants t
                where t.id = p_product_tenant_id and t.client_empresa_id = p_empresa_id)
  ) then
    raise exception 'eva_active_context_tenant_denied' using errcode = '42501';
  end if;
  if v_source !~ '^[a-z][a-z0-9_.-]{1,40}$' then
    raise exception 'eva_active_context_source_invalid' using errcode = '22023';
  end if;

  select empresa_id into v_previous from private.eva_user_active_context where user_id = v_user for update;

  insert into private.eva_user_active_context(user_id, empresa_id, product_tenant_id, updated_at)
  values (v_user, p_empresa_id, p_product_tenant_id, now())
  on conflict (user_id) do update set
    empresa_id = excluded.empresa_id,
    product_tenant_id = excluded.product_tenant_id,
    updated_at = excluded.updated_at;

  -- Só a troca de verdade vira evento (abrir a EVA de novo na mesma empresa não).
  if v_previous is distinct from p_empresa_id or p_product_tenant_id is not null then
    insert into private.eva_user_active_context_events(user_id, empresa_id, product_tenant_id,
      previous_empresa_id, source)
    values (v_user, p_empresa_id, p_product_tenant_id, v_previous, v_source);
  end if;

  return private.eva_active_context_json(v_user);
end;
$$;

create or replace function public.eva_active_context()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'eva_active_context_access_denied' using errcode = '42501';
  end if;
  return private.eva_active_context_json(auth.uid());
end;
$$;

revoke all on function private.eva_active_context_valid(uuid) from public, anon, authenticated;
revoke all on function private.eva_active_empresa_id(uuid) from public, anon, authenticated;
revoke all on function private.eva_active_context_json(uuid) from public, anon, authenticated;
revoke all on function public.eva_set_active_context(uuid, uuid, text) from public, anon;
revoke all on function public.eva_active_context() from public, anon;
grant execute on function public.eva_set_active_context(uuid, uuid, text) to authenticated;
grant execute on function public.eva_active_context() to authenticated;

commit;
