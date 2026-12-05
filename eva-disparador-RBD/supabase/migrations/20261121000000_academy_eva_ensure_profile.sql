begin;

-- Academy como modulo da EVA: primeiro acesso cria/atualiza o perfil do colaborador.
--
-- academy.eva_ensure_profile(p_user_id, p_email, p_name, p_role)
--
-- SECURITY DEFINER justificado: o app Academy conecta como academy_app, que so
-- alcanca o schema academy. Conferir se o usuario e colaborador ativo da EVA exige
-- ler public.profiles, public.crm_empresa_members, public.crm_empresas e
-- public.user_roles, que academy_app nao le. A funcao nao devolve dados desses
-- schemas (so ids do proprio academy e o papel resolvido).
-- search_path fixo e vazio; todo objeto vai qualificado.
-- EXECUTE somente para academy_app (revogado de public, anon, authenticated, service_role).
--
-- Regras:
--  * colaborador ativo = public.profiles.active, membro ativo de uma crm_empresa ativa
--    e, se tiver papeis, ao menos um diferente de 'client' (so-cliente e recusado);
--  * o papel no Academy vem do banco da EVA (user_roles), nunca do parametro:
--    admin/c_level => admin; supervisor/sales_manager/franchise_manager => manager;
--    demais => seller. p_role so e validado (lista fechada) e nao eleva privilegio;
--  * idempotente: chamar N vezes nao duplica profile nem seller.
-- Somente aditivo. Nada de empresa_id: todo colaborador ativo ve todos os cursos.

create or replace function academy.eva_ensure_profile(
  p_user_id uuid,
  p_email text,
  p_name text,
  p_role text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_profile public.profiles%rowtype;
  v_role text;
  v_email text;
  v_name text;
  v_profile_id uuid;
  v_seller_id uuid;
begin
  if p_user_id is null then
    raise exception 'Usuario obrigatorio' using errcode = '22023';
  end if;
  if p_role is null or p_role not in ('seller', 'supervisor', 'sales_manager', 'franchise_manager', 'c_level', 'admin') then
    raise exception 'Papel invalido' using errcode = '22023';
  end if;

  select * into v_profile from public.profiles p where p.id = p_user_id;
  if not found
    or not v_profile.active
    or not exists (
      select 1
      from public.crm_empresa_members m
      join public.crm_empresas e on e.id = m.empresa_id
      where m.user_id = p_user_id and m.active and e.active
    )
    or (
      exists (select 1 from public.user_roles r where r.user_id = p_user_id)
      and not exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text <> 'client')
    )
  then
    raise exception 'Operacao nao autorizada' using errcode = '42501';
  end if;

  v_role := case
    when exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text in ('admin', 'c_level')) then 'admin'
    when exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text in ('supervisor', 'sales_manager', 'franchise_manager')) then 'manager'
    else 'seller'
  end;

  v_email := lower(btrim(coalesce(nullif(btrim(v_profile.email), ''), p_email, '')));
  if v_email = '' then
    raise exception 'E-mail obrigatorio' using errcode = '22023';
  end if;
  v_name := coalesce(nullif(btrim(v_profile.name), ''), nullif(btrim(p_name), ''), v_email);

  -- 1) perfil ja ligado ao usuario EVA
  select ap.id into v_profile_id from academy.profiles ap where ap.user_id = p_user_id;

  -- 2) perfil legado ainda sem ligacao, mesmo e-mail (so se for candidato unico)
  if v_profile_id is null then
    select min(ap.id::text)::uuid into v_profile_id
    from academy.profiles ap
    where ap.user_id is null and lower(ap.email) = v_email
    having count(*) = 1;
  end if;

  if v_profile_id is null then
    insert into academy.profiles (name, email, role, central_status, user_id, identity_link_method, identity_linked_at, last_synced_at)
    values (v_name, v_email, v_role, 'active', p_user_id, 'supabase_auth', pg_catalog.now(), pg_catalog.now())
    on conflict (user_id) do nothing
    returning id into v_profile_id;
    if v_profile_id is null then
      select ap.id into v_profile_id from academy.profiles ap where ap.user_id = p_user_id;
    end if;
  end if;

  update academy.profiles ap
  set name = v_name,
      email = v_email,
      role = v_role,
      central_status = 'active',
      user_id = p_user_id,
      identity_link_method = coalesce(ap.identity_link_method, 'supabase_auth'),
      identity_linked_at = coalesce(ap.identity_linked_at, pg_catalog.now()),
      last_synced_at = pg_catalog.now(),
      updated_at = pg_catalog.now()
  where ap.id = v_profile_id;

  insert into academy.sellers (profile_id) values (v_profile_id)
  on conflict (profile_id) do nothing;
  select s.id into v_seller_id from academy.sellers s where s.profile_id = v_profile_id;

  return jsonb_build_object('profile_id', v_profile_id, 'seller_id', v_seller_id, 'role', v_role);
end;
$$;

revoke all on function academy.eva_ensure_profile(uuid, text, text, text) from public, anon, authenticated, service_role;
grant execute on function academy.eva_ensure_profile(uuid, text, text, text) to academy_app;

comment on function academy.eva_ensure_profile(uuid, text, text, text) is
  'Academy modulo da EVA: cria/atualiza academy.profiles e academy.sellers do colaborador ativo. DEFINER; so academy_app executa.';

commit;
