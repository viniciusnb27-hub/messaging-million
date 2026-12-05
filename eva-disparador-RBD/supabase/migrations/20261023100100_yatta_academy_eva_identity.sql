begin;

-- Yatta Academy: link academy.profiles to the EVA user (auth.users.id =
-- public.profiles.id), used by the lead release gate.
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23
-- because the cutover SQL was applied from another machine and never committed
-- (supabase_migrations.schema_migrations has this version with empty statements).
-- Production already has this version recorded, so this file is never re-applied
-- in production. Function bodies are pg_get_functiondef output, verbatim.
--
-- Scope: academy.resolve_eva_user_id, academy.profiles_link_eva_user (+ trigger
-- link_eva_user on academy.profiles), academy.link_eva_identities.

comment on column academy.profiles.user_id is 'auth.users.id (= public.profiles.id) do EVA. Chave usada pela liberacao de leads.';

CREATE OR REPLACE FUNCTION academy.resolve_eva_user_id(p_central_user_id text, p_email text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid;
  v_email text := lower(btrim(coalesce(p_email, '')));
begin
  if p_central_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select profile.id into v_user
    from public.profiles profile
    where profile.central_user_id = p_central_user_id::uuid
       or profile.id = p_central_user_id::uuid
    order by case when profile.central_user_id = p_central_user_id::uuid then 0 else 1 end
    limit 1;
    if v_user is not null then
      return v_user;
    end if;
  end if;

  if v_email <> '' then
    select min(u.id::text)::uuid into v_user
    from auth.users u
    where lower(u.email) = v_email
    having count(*) = 1;
  end if;
  return v_user;
end;
$function$;

CREATE OR REPLACE FUNCTION academy.profiles_link_eva_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid;
begin
  if new.user_id is not null then
    return new;
  end if;
  v_user := academy.resolve_eva_user_id(new.central_user_id, new.email);
  if v_user is null then
    return new;
  end if;
  if exists (select 1 from academy.profiles other where other.user_id = v_user and other.id <> new.id) then
    return new; -- conflito: resolver manualmente (relatorio do PLANO.md)
  end if;
  new.user_id := v_user;
  new.identity_link_method := case
    when exists (select 1 from public.profiles p where p.id = v_user and p.central_user_id::text = new.central_user_id)
      then 'central_user_id'
    when new.central_user_id = v_user::text then 'supabase_auth'
    else 'email'
  end;
  new.identity_linked_at := pg_catalog.now();
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION academy.link_eva_identities()
 RETURNS TABLE(link_method text, total bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- Toca somente nas linhas sem ligacao que agora resolvem para um usuario livre;
  -- o trigger link_eva_user faz a ligacao. Linhas sem correspondencia nao sao alteradas.
  update academy.profiles ap
  set email = ap.email
  from (
    select p.id, academy.resolve_eva_user_id(p.central_user_id, p.email) as eva_user_id
    from academy.profiles p
    where p.user_id is null
  ) candidate
  where candidate.id = ap.id
    and candidate.eva_user_id is not null
    and not exists (select 1 from academy.profiles other where other.user_id = candidate.eva_user_id);

  return query
  select coalesce(ap.identity_link_method, 'unlinked') as link_method, count(*) as total
  from academy.profiles ap
  group by 1
  order by 1;
end;
$function$;

drop trigger if exists link_eva_user on academy.profiles;
create trigger link_eva_user before insert or update of central_user_id, email, user_id on academy.profiles for each row execute function academy.profiles_link_eva_user();

-- Grants exactly as in production.
revoke all on function academy.resolve_eva_user_id(text, text) from public, anon, authenticated;
revoke all on function academy.profiles_link_eva_user() from public, anon, authenticated, service_role, academy_app;
revoke all on function academy.link_eva_identities() from public, anon, authenticated, academy_app;
grant execute on function academy.resolve_eva_user_id(text, text) to academy_app, service_role;
grant execute on function academy.link_eva_identities() to service_role;

commit;
