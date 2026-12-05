-- Gestor de API: a Diretoria gera e autoriza as credenciais dos parceiros da Yatta API.
--
-- * Flag eva.api_manager nasce OFF e decide só a tela; as RPCs já exigem a Diretoria.
-- * Credencial = client_id + client_secret. O segredo tem 256 bits, é gerado no banco, sai uma
--   única vez na resposta e fica guardado só como SHA-256.
-- * Credencial nasce "pending" e não vale até ser autorizada. Revogar é definitivo.
-- * Nenhuma RPC devolve hash. A auditoria nunca guarda segredo.
-- * Parceiro é entidade própria, identificada pelo nome: quando a credencial é trocada, os vínculos
--   do parceiro continuam valendo.
-- * Nada aqui emite token de acesso nem abre API pública. A troca em /oauth/token vem depois.
--
-- Só aditiva. Não aplicar em produção sem o dono pedir. Rollback: forward-fix.

begin;

-- dono: Ederson (Diretoria) liga e desliga.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.api_manager',false)
on conflict(flag_key) do nothing;

create table private.eva_api_scopes (
  scope text primary key,
  product text not null,
  label text not null
);

alter table private.eva_api_scopes enable row level security;
revoke all on table private.eva_api_scopes from public, anon, authenticated, service_role;

insert into private.eva_api_scopes(scope,product,label) values
  ('webhooks.manage','Base','Gerenciar webhooks'),
  ('events.read','Base','Ler e reenviar eventos'),
  ('usage.read','Base','Ler consumo'),
  ('mobimedical.companies.read','MobiMedical','Ler empresas'),
  ('mobimedical.companies.write','MobiMedical','Criar e alterar empresas'),
  ('mobimedical.lives.read','MobiMedical','Ler vidas e elegibilidade'),
  ('mobimedical.lives.write','MobiMedical','Incluir, alterar, suspender e cancelar vidas'),
  ('mobimedical.access.write','MobiMedical','Gerar links de acesso'),
  ('mobimedical.billing.read','MobiMedical','Ler faturas e uso agregado'),
  ('cardapio.stores.read','Cardápio','Ler lojas e cardápios'),
  ('cardapio.stores.write','Cardápio','Alterar disponibilidade e logística'),
  ('cardapio.orders.read','Cardápio','Ler pedidos e eventos'),
  ('cardapio.orders.write','Cardápio','Criar e movimentar pedidos'),
  ('cardapio.delivery.write','Cardápio','Cotar e despachar entregas'),
  ('gestor.customers.read','Gestor','Ler clientes'),
  ('gestor.customers.write','Gestor','Criar e alterar clientes'),
  ('gestor.sales.read','Gestor','Ler ofertas, cotações e vendas'),
  ('gestor.sales.write','Gestor','Criar cotações e vendas'),
  ('gestor.billing.read','Gestor','Ler cobranças'),
  ('gestor.billing.write','Gestor','Criar cobranças');

create table private.eva_api_partners (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  name text not null check (char_length(btrim(name)) between 2 and 160),
  name_key text generated always as (lower(btrim(name))) stored,
  created_at timestamptz not null default now(),
  unique (empresa_id, name_key)
);

alter table private.eva_api_partners enable row level security;
revoke all on table private.eva_api_partners from public, anon, authenticated, service_role;

create table private.eva_api_clients (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  partner_id uuid not null references private.eva_api_partners(id),
  partner_name text not null check (char_length(btrim(partner_name)) between 2 and 160),
  description text check (char_length(description) <= 500),
  environment text not null check (environment in ('sandbox','production')),
  client_id text not null unique,
  secret_hash text not null,
  secret_last4 text not null,
  scopes text[] not null check (cardinality(scopes) > 0),
  status text not null default 'pending' check (status in ('pending','authorized','revoked')),
  expires_at timestamptz,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  authorized_by uuid,
  authorized_at timestamptz,
  revoked_by uuid,
  revoked_at timestamptz,
  revoke_reason text check (char_length(revoke_reason) <= 500),
  secret_rotated_at timestamptz
);

create index eva_api_clients_empresa_idx on private.eva_api_clients(empresa_id, created_at desc);

alter table private.eva_api_clients enable row level security;
revoke all on table private.eva_api_clients from public, anon, authenticated, service_role;

create table private.eva_api_client_audit (
  id bigint generated always as identity primary key,
  api_client_id uuid not null references private.eva_api_clients(id),
  action text not null check (action in ('created','authorized','revoked','secret_rotated')),
  actor_id uuid not null,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index eva_api_client_audit_client_idx
  on private.eva_api_client_audit(api_client_id, created_at desc);

alter table private.eva_api_client_audit enable row level security;
revoke all on table private.eva_api_client_audit from public, anon, authenticated, service_role;

create function private.eva_api_manager_require(p_empresa uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if auth.uid() is null or p_empresa is null
     or not coalesce(private.eva_is_diretoria(p_empresa, auth.uid()), false) then
    raise exception 'API-MANAGER-403' using errcode = '42501';
  end if;
end;
$$;

revoke all on function private.eva_api_manager_require(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_api_client_json(p_client private.eva_api_clients)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_client.id,
    'partner_name', p_client.partner_name,
    'description', p_client.description,
    'environment', p_client.environment,
    'client_id', p_client.client_id,
    'secret_last4', p_client.secret_last4,
    'scopes', to_jsonb(p_client.scopes),
    'status', p_client.status,
    'expired', p_client.expires_at is not null and p_client.expires_at <= now(),
    'expires_at', p_client.expires_at,
    'created_at', p_client.created_at,
    'authorized_at', p_client.authorized_at,
    'revoked_at', p_client.revoked_at,
    'revoke_reason', p_client.revoke_reason,
    'secret_rotated_at', p_client.secret_rotated_at
  );
$$;

revoke all on function private.eva_api_client_json(private.eva_api_clients)
  from public, anon, authenticated, service_role;

create function private.eva_api_secret_new()
returns text
language sql
volatile
set search_path = ''
as $$
  select 'yat_sk_' || encode(extensions.gen_random_bytes(32), 'hex');
$$;

revoke all on function private.eva_api_secret_new()
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): as tabelas ficam em private, sem GRANT para a API; o gate da
-- Diretoria é a primeira instrução e o recorte por empresa vale em toda leitura.
create function public.eva_api_manager_scope_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_api_manager_require(p_empresa_id);
  return coalesce((
    select jsonb_agg(
      jsonb_build_object('scope', s.scope, 'product', s.product, 'label', s.label)
      order by s.product, s.scope)
    from private.eva_api_scopes s
  ), '[]'::jsonb);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_manager_scope_list.
create function public.eva_api_client_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_api_manager_require(p_empresa_id);
  return coalesce((
    select jsonb_agg(private.eva_api_client_json(c) order by c.created_at desc)
    from (
      select * from private.eva_api_clients
      where empresa_id = p_empresa_id
      order by created_at desc
      limit 200
    ) c
  ), '[]'::jsonb);
end;
$$;

-- SECURITY DEFINER (justificativa): lê tabela em private. O gate da Diretoria é a primeira instrução.
create function public.eva_api_partner_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_api_manager_require(p_empresa_id);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'created_at', p.created_at,
      'client_count', (select count(*) from private.eva_api_clients c where c.partner_id = p.id)
    ) order by p.name_key)
    from private.eva_api_partners p
    where p.empresa_id = p_empresa_id
  ), '[]'::jsonb);
end;
$$;

-- SECURITY DEFINER (justificativa): grava em private. O gate da Diretoria é a primeira instrução.
-- Criar parceiro é um passo à parte, e um nome já existente é recusado em vez de reaproveitado.
create function public.eva_api_partner_create(p_empresa_id uuid, p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_partner private.eva_api_partners;
begin
  perform private.eva_api_manager_require(p_empresa_id);
  if p_name is null or char_length(btrim(p_name)) not between 2 and 160 then
    raise exception 'API-MANAGER-422-PARTNER-NAME' using errcode = '22023';
  end if;
  begin
    insert into private.eva_api_partners(empresa_id, name)
    values (p_empresa_id, btrim(p_name))
    returning * into v_partner;
  exception when unique_violation then
    raise exception 'API-MANAGER-409-PARTNER' using errcode = '23505';
  end;
  return jsonb_build_object('id', v_partner.id, 'name', v_partner.name,
    'created_at', v_partner.created_at, 'client_count', 0);
end;
$$;

-- SECURITY DEFINER (justificativa): grava em private e gera o segredo no banco, para ele nunca
-- passar pelo navegador antes de existir. O gate da Diretoria é a primeira instrução.
create function public.eva_api_client_create(
  p_empresa_id uuid,
  p_partner_id uuid,
  p_description text,
  p_environment text,
  p_scopes text[],
  p_expires_at timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_secret text;
  v_client private.eva_api_clients;
  v_prefix text;
  v_partner private.eva_api_partners;
begin
  perform private.eva_api_manager_require(p_empresa_id);

  -- O parceiro vem escolhido da lista, nunca casado por nome: nome repetido não funde parceiros.
  select * into v_partner from private.eva_api_partners
  where id = p_partner_id and empresa_id = p_empresa_id;
  if v_partner.id is null then
    raise exception 'API-MANAGER-404-PARTNER' using errcode = '22023';
  end if;

  if p_environment is null or p_environment not in ('sandbox','production') then
    raise exception 'API-MANAGER-422-ENVIRONMENT' using errcode = '22023';
  end if;
  if p_scopes is null or cardinality(p_scopes) = 0
     or exists (
       select 1 from unnest(p_scopes) requested(scope)
       where not exists (select 1 from private.eva_api_scopes s where s.scope = requested.scope)
     ) then
    raise exception 'API-MANAGER-422-SCOPES' using errcode = '22023';
  end if;
  if p_expires_at is not null and p_expires_at <= now() then
    raise exception 'API-MANAGER-422-EXPIRES' using errcode = '22023';
  end if;

  v_secret := private.eva_api_secret_new();
  v_prefix := case when p_environment = 'production' then 'yat_live_' else 'yat_test_' end;

  insert into private.eva_api_clients(
    empresa_id, partner_id, partner_name, description, environment, client_id, secret_hash, secret_last4,
    scopes, expires_at, created_by
  )
  values (
    p_empresa_id,
    v_partner.id,
    v_partner.name,
    nullif(btrim(p_description), ''),
    p_environment,
    v_prefix || encode(extensions.gen_random_bytes(12), 'hex'),
    encode(extensions.digest(v_secret, 'sha256'), 'hex'),
    right(v_secret, 4),
    (select array_agg(distinct scope order by scope) from unnest(p_scopes) requested(scope)),
    p_expires_at,
    auth.uid()
  )
  returning * into v_client;

  insert into private.eva_api_client_audit(api_client_id, action, actor_id, detail)
  values (v_client.id, 'created', auth.uid(),
    jsonb_build_object('environment', v_client.environment, 'scopes', to_jsonb(v_client.scopes)));

  return private.eva_api_client_json(v_client) || jsonb_build_object('client_secret', v_secret);
end;
$$;

-- SECURITY DEFINER (justificativa): altera tabela em private. O gate da Diretoria é a primeira
-- instrução; a linha é travada e recortada pela empresa antes de mudar de estado.
create function public.eva_api_client_authorize(p_empresa_id uuid, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients;
begin
  perform private.eva_api_manager_require(p_empresa_id);

  select * into v_client from private.eva_api_clients
  where id = p_client_id and empresa_id = p_empresa_id
  for update;
  if not found then
    raise exception 'API-MANAGER-404' using errcode = 'P0002';
  end if;
  if v_client.status <> 'pending' then
    raise exception 'API-MANAGER-409-STATUS' using errcode = '55000';
  end if;
  if v_client.expires_at is not null and v_client.expires_at <= now() then
    raise exception 'API-MANAGER-409-EXPIRED' using errcode = '55000';
  end if;

  update private.eva_api_clients
  set status = 'authorized', authorized_by = auth.uid(), authorized_at = now()
  where id = p_client_id
  returning * into v_client;

  insert into private.eva_api_client_audit(api_client_id, action, actor_id)
  values (v_client.id, 'authorized', auth.uid());

  return private.eva_api_client_json(v_client);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_client_authorize.
create function public.eva_api_client_revoke(
  p_empresa_id uuid,
  p_client_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients;
  v_reason text := nullif(btrim(p_reason), '');
begin
  perform private.eva_api_manager_require(p_empresa_id);

  if v_reason is null then
    raise exception 'API-MANAGER-422-REASON' using errcode = '22023';
  end if;

  select * into v_client from private.eva_api_clients
  where id = p_client_id and empresa_id = p_empresa_id
  for update;
  if not found then
    raise exception 'API-MANAGER-404' using errcode = 'P0002';
  end if;
  if v_client.status = 'revoked' then
    raise exception 'API-MANAGER-409-STATUS' using errcode = '55000';
  end if;

  update private.eva_api_clients
  set status = 'revoked', revoked_by = auth.uid(), revoked_at = now(), revoke_reason = v_reason
  where id = p_client_id
  returning * into v_client;

  insert into private.eva_api_client_audit(api_client_id, action, actor_id, detail)
  values (v_client.id, 'revoked', auth.uid(), jsonb_build_object('reason', v_reason));

  return private.eva_api_client_json(v_client);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_client_authorize. O segredo antigo morre na
-- hora, e o novo sai uma única vez.
create function public.eva_api_client_rotate_secret(p_empresa_id uuid, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients;
  v_secret text;
begin
  perform private.eva_api_manager_require(p_empresa_id);

  select * into v_client from private.eva_api_clients
  where id = p_client_id and empresa_id = p_empresa_id
  for update;
  if not found then
    raise exception 'API-MANAGER-404' using errcode = 'P0002';
  end if;
  if v_client.status = 'revoked' then
    raise exception 'API-MANAGER-409-STATUS' using errcode = '55000';
  end if;

  v_secret := private.eva_api_secret_new();

  update private.eva_api_clients
  set secret_hash = encode(extensions.digest(v_secret, 'sha256'), 'hex'),
      secret_last4 = right(v_secret, 4),
      secret_rotated_at = now()
  where id = p_client_id
  returning * into v_client;

  insert into private.eva_api_client_audit(api_client_id, action, actor_id)
  values (v_client.id, 'secret_rotated', auth.uid());

  return private.eva_api_client_json(v_client) || jsonb_build_object('client_secret', v_secret);
end;
$$;

revoke all on function public.eva_api_manager_scope_list(uuid) from public, anon, service_role;
revoke all on function public.eva_api_client_list(uuid) from public, anon, service_role;
revoke all on function public.eva_api_partner_list(uuid) from public, anon, service_role;
revoke all on function public.eva_api_partner_create(uuid,text) from public, anon, service_role;
revoke all on function public.eva_api_client_create(uuid,uuid,text,text,text[],timestamptz)
  from public, anon, service_role;
revoke all on function public.eva_api_client_authorize(uuid,uuid) from public, anon, service_role;
revoke all on function public.eva_api_client_revoke(uuid,uuid,text) from public, anon, service_role;
revoke all on function public.eva_api_client_rotate_secret(uuid,uuid)
  from public, anon, service_role;

grant execute on function public.eva_api_manager_scope_list(uuid) to authenticated;
grant execute on function public.eva_api_client_list(uuid) to authenticated;
grant execute on function public.eva_api_partner_list(uuid) to authenticated;
grant execute on function public.eva_api_partner_create(uuid,text) to authenticated;
grant execute on function public.eva_api_client_create(uuid,uuid,text,text,text[],timestamptz)
  to authenticated;
grant execute on function public.eva_api_client_authorize(uuid,uuid) to authenticated;
grant execute on function public.eva_api_client_revoke(uuid,uuid,text) to authenticated;
grant execute on function public.eva_api_client_rotate_secret(uuid,uuid) to authenticated;

commit;
