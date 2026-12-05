-- Emissão de token da Yatta API a partir das credenciais do Gestor de API.
--
-- * O token é opaco, dura 1 hora e fica guardado só como SHA-256. O texto do token e o segredo
--   do parceiro nunca entram no banco: a Edge yatta-api-token manda apenas os hashes.
-- * Revogar, vencer ou trocar o segredo derruba na hora os tokens já emitidos, porque a consulta
--   sempre confere a credencial.
-- * As duas RPCs são só para service_role. A Edge nasce desligada (EVA_API_TOKEN_ENABLED).
--
-- Só aditiva. Não aplicar em produção sem o dono pedir. Rollback: forward-fix.

begin;

create table private.eva_api_access_tokens (
  token_hash text primary key,
  api_client_id uuid not null references private.eva_api_clients(id),
  scopes text[] not null check (cardinality(scopes) > 0),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);

create index eva_api_access_tokens_client_idx
  on private.eva_api_access_tokens(api_client_id, expires_at);

alter table private.eva_api_access_tokens enable row level security;
revoke all on table private.eva_api_access_tokens from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): as tabelas ficam em private e sem GRANT; só a Edge de token
-- chama, com service_role, e a resposta nunca diz se o erro foi no id ou no segredo.
create function public.eva_api_token_issue(
  p_client_id text,
  p_secret_hash text,
  p_token_hash text,
  p_scopes text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients;
  v_scopes text[];
  v_ttl constant integer := 3600;
begin
  select * into v_client from private.eva_api_clients
  where client_id = p_client_id
    and secret_hash = p_secret_hash
    and status = 'authorized'
    and (expires_at is null or expires_at > now())
  -- Espera uma rotação ou revogação em curso terminar e reavalia: token com segredo antigo não nasce.
  for share;
  if not found then
    return jsonb_build_object('error', 'invalid_client');
  end if;

  if p_scopes is null or cardinality(p_scopes) = 0 then
    v_scopes := v_client.scopes;
  elsif p_scopes <@ v_client.scopes then
    select array_agg(distinct scope order by scope) into v_scopes
    from unnest(p_scopes) requested(scope);
  else
    return jsonb_build_object('error', 'invalid_scope');
  end if;

  delete from private.eva_api_access_tokens
  where api_client_id = v_client.id and expires_at <= now();

  insert into private.eva_api_access_tokens(token_hash, api_client_id, scopes, expires_at)
  values (p_token_hash, v_client.id, v_scopes, now() + make_interval(secs => v_ttl));

  return jsonb_build_object('scopes', to_jsonb(v_scopes), 'expires_in', v_ttl);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_token_issue. Serve às futuras APIs, que só
-- recebem o hash do token apresentado.
create function public.eva_api_token_introspect(p_token_hash text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object(
      'active', true,
      'api_client_id', c.id,
      'empresa_id', c.empresa_id,
      'environment', c.environment,
      'scopes', to_jsonb(t.scopes),
      'expires_at', t.expires_at
    )
    from private.eva_api_access_tokens t
    join private.eva_api_clients c on c.id = t.api_client_id
    where t.token_hash = p_token_hash
      and t.expires_at > now()
      and c.status = 'authorized'
      and (c.expires_at is null or c.expires_at > now())
      and (c.secret_rotated_at is null or t.created_at >= c.secret_rotated_at)
  ), jsonb_build_object('active', false));
$$;

revoke all on function public.eva_api_token_issue(text,text,text,text[])
  from public, anon, authenticated;
revoke all on function public.eva_api_token_introspect(text) from public, anon, authenticated;

grant execute on function public.eva_api_token_issue(text,text,text,text[]) to service_role;
grant execute on function public.eva_api_token_introspect(text) to service_role;

commit;
