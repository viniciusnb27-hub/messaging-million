-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170023_auth_membership_hardening.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Frente 30: vínculo a tenant e papel só a partir de fonte controlada pelo
-- servidor.
--
-- Falha corrigida (202609200010): gestor_private.handle_new_auth_user lia tenant_slug e
-- requested_role (padrão ADMIN) de auth.users.raw_user_meta_data, que o próprio
-- usuário escreve no signUp e em supabase.auth.updateUser({ data }). Qualquer
-- pessoa logada podia virar OWNER/ADMIN de qualquer tenant, e o gatilho também
-- reativava vínculos suspensos ou encerrados.
--
-- A partir daqui:
--   * raw_user_meta_data só alimenta o perfil (nome); nunca vínculo nem papel;
--   * o vínculo vem de um convite gravado por admin do tenant ou pelo backend
--     (gestor.organization_invitations: organização, e-mail, papel, expiração e
--     uso único), consumido quando o e-mail do usuário está confirmado; ou
--   * de raw_app_meta_data (tenant_slug + tenant_role), que só o service_role
--     escreve pela API admin do Auth;
--   * não existe papel padrão: sem papel válido, nada é concedido;
--   * vínculo SUSPENDED/ENDED nunca é reativado por gatilho.
-- Nenhum membro existente é removido.
begin;

-- ---------------------------------------------------------------------------
-- Convites
-- ---------------------------------------------------------------------------
create table if not exists gestor.organization_invitations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id) on delete cascade,
  email citext not null check (email::text ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  role_id uuid not null references gestor.roles(id) on delete cascade,
  default_unit_id uuid references gestor.units(id),
  expires_at timestamptz not null,
  created_by uuid references gestor.profiles(id),
  created_via text not null default 'COMMAND' check (created_via in ('COMMAND', 'SERVICE')),
  accepted_at timestamptz,
  accepted_by uuid references gestor.profiles(id),
  revoked_at timestamptz,
  revoked_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (accepted_at is null or revoked_at is null),
  check ((accepted_at is null) = (accepted_by is null))
);

comment on table gestor.organization_invitations is
  'Convites de acesso ao tenant. Única fonte, além de app_metadata gravado pelo service_role, '
  'para criar vínculo e papel a partir do cadastro no Auth. Uso único e com expiração.';

-- Um convite pendente por e-mail e organização (um novo substitui o anterior).
create unique index if not exists organization_invitations_pending_uidx
  on gestor.organization_invitations (organization_id, email)
  where accepted_at is null and revoked_at is null;
create index if not exists organization_invitations_email_idx
  on gestor.organization_invitations (email)
  where accepted_at is null and revoked_at is null;

drop trigger if exists organization_invitations_touch_updated_at on gestor.organization_invitations;
create trigger organization_invitations_touch_updated_at
before update on gestor.organization_invitations
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists organization_invitations_audit on gestor.organization_invitations;
create trigger organization_invitations_audit
after insert or update or delete on gestor.organization_invitations
for each row execute function gestor_private.audit_row_change();

alter table gestor.organization_invitations enable row level security;

drop policy if exists organization_invitations_admin_read on gestor.organization_invitations;
create policy organization_invitations_admin_read
on gestor.organization_invitations for select
to authenticated
using (gestor_private.has_permission(organization_id, 'admin.full'));

-- Escrita só pelos comandos abaixo.
revoke all on table gestor.organization_invitations from public, anon, authenticated;
grant select on table gestor.organization_invitations to authenticated;
grant all on table gestor.organization_invitations to service_role;

-- ---------------------------------------------------------------------------
-- Concessão interna: vínculo + papel, sem reativar vínculo suspenso/encerrado
-- ---------------------------------------------------------------------------
create or replace function gestor_private.grant_organization_role(
  target_user_id uuid,
  target_organization_id uuid,
  target_role_id uuid,
  target_unit_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_membership gestor.organization_memberships%rowtype;
  v_unit_id uuid := target_unit_id;
begin
  if not exists (
    select 1 from gestor.roles r
    where r.id = target_role_id and r.organization_id = target_organization_id
  ) then
    raise exception 'role does not belong to organization' using errcode = '22023';
  end if;

  if v_unit_id is not null and not exists (
    select 1 from gestor.units u
    where u.id = v_unit_id and u.organization_id = target_organization_id
  ) then
    v_unit_id := null;
  end if;
  if v_unit_id is null then
    select u.id into v_unit_id
    from gestor.units u
    where u.organization_id = target_organization_id
      and u.status = 'ACTIVE'
    order by u.created_at
    limit 1;
  end if;

  -- O perfil normalmente já existe (gatilho de perfil); garante a FK.
  insert into gestor.profiles (id, full_name, status, mfa_required)
  select au.id, coalesce(nullif(au.raw_user_meta_data->>'full_name', ''), split_part(au.email, '@', 1), 'Usuário'), 'ACTIVE', false
  from auth.users au
  where au.id = target_user_id
  on conflict (id) do nothing;

  insert into gestor.organization_memberships (organization_id, profile_id, default_unit_id, status)
  values (target_organization_id, target_user_id, v_unit_id, 'ACTIVE')
  on conflict (organization_id, profile_id) do update set
    status = case
      when gestor.organization_memberships.status = 'INVITED' then 'ACTIVE'
      else gestor.organization_memberships.status
    end,
    default_unit_id = coalesce(gestor.organization_memberships.default_unit_id, excluded.default_unit_id),
    updated_at = timezone('utc', now())
  returning * into v_membership;

  insert into gestor.membership_roles (membership_id, role_id)
  values (v_membership.id, target_role_id)
  on conflict do nothing;

  return v_membership.id;
end;
$$;

-- Consome os convites válidos (não expirados, não usados, não revogados) do
-- e-mail confirmado do usuário. Retorna quantos convites foram usados.
create or replace function gestor_private.consume_organization_invitations(target_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_user record;
  v_invite gestor.organization_invitations%rowtype;
  v_count integer := 0;
begin
  select au.id, au.email, au.email_confirmed_at
  into v_user
  from auth.users au
  where au.id = target_user_id;

  -- E-mail não confirmado não prova posse da caixa postal: não consome.
  if v_user.id is null or v_user.email is null or v_user.email_confirmed_at is null then
    return 0;
  end if;

  for v_invite in
    select i.*
    from gestor.organization_invitations i
    where i.email = v_user.email::citext
      and i.accepted_at is null
      and i.revoked_at is null
      and i.expires_at > timezone('utc', now())
    order by i.created_at
    for update skip locked
  loop
    perform gestor_private.grant_organization_role(
      v_user.id, v_invite.organization_id, v_invite.role_id, v_invite.default_unit_id
    );
    update gestor.organization_invitations
    set accepted_at = timezone('utc', now()),
        accepted_by = v_user.id
    where id = v_invite.id;
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- Gatilhos em auth.users
-- ---------------------------------------------------------------------------

-- Perfil a partir de user_metadata (nome). Inofensivo: não cria vínculo nem
-- papel. Mantém o nome da função de 202609200010 para que nenhum gatilho
-- antigo recriado volte a conceder acesso.
create or replace function gestor_private.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = gestor, auth, extensions
as $$
begin
  insert into gestor.profiles (id, full_name, display_name, status, mfa_required)
  values (
    new.id,
    coalesce(nullif(new.raw_user_meta_data->>'full_name', ''), split_part(new.email, '@', 1), 'Usuário'),
    coalesce(new.raw_user_meta_data->>'display_name', new.raw_user_meta_data->>'full_name'),
    'ACTIVE',
    false
  )
  on conflict (id) do update set
    full_name = excluded.full_name,
    display_name = coalesce(excluded.display_name, gestor.profiles.display_name),
    updated_at = timezone('utc', now());

  return new;
end;
$$;

-- [gestor] Perfil do GestorFlow só para quem tem vínculo com uma empresa cliente.
create or replace function gestor_private.ensure_auth_user_profile(
  target_user_id uuid,
  target_email text,
  target_user_metadata jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into gestor.profiles (id, full_name, display_name, status, mfa_required)
  values (
    target_user_id,
    coalesce(nullif(target_user_metadata->>'full_name', ''), split_part(target_email, '@', 1), 'Usuário'),
    coalesce(target_user_metadata->>'display_name', target_user_metadata->>'full_name'),
    'ACTIVE',
    false
  )
  on conflict (id) do nothing;
end;
$$;

revoke all on function gestor_private.ensure_auth_user_profile(uuid, text, jsonb) from public, anon, authenticated;

-- Vínculo a partir de fonte do servidor: app_metadata (service_role) e
-- convites do e-mail confirmado.
create or replace function gestor_private.handle_auth_user_membership()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_slug text := nullif(btrim(coalesce(new.raw_app_meta_data->>'gestor_tenant_slug', '')), '');
  v_role_code text := nullif(btrim(coalesce(new.raw_app_meta_data->>'gestor_tenant_role', '')), '');
  v_app_changed boolean := true;
  v_confirmation_changed boolean := true;
  v_organization_id uuid;
  v_role_id uuid;
begin
  -- [gestor] No banco da EVA este gatilho roda para todo usuário (pacientes, vendedores...).
  -- Só age com fonte do servidor para o GestorFlow: app_metadata gestor_* ou convite pendente.
  if v_slug is null and not exists (
    select 1
    from gestor.organization_invitations i
    where i.email = new.email::extensions.citext
      and i.accepted_at is null
      and i.revoked_at is null
      and i.expires_at > timezone('utc', now())
  ) then
    return new;
  end if;

  perform gestor_private.ensure_auth_user_profile(new.id, new.email, new.raw_user_meta_data);

  if tg_op = 'UPDATE' then
    v_app_changed :=
      (old.raw_app_meta_data->>'gestor_tenant_slug') is distinct from (new.raw_app_meta_data->>'gestor_tenant_slug')
      or (old.raw_app_meta_data->>'gestor_tenant_role') is distinct from (new.raw_app_meta_data->>'gestor_tenant_role');
    v_confirmation_changed :=
      old.email_confirmed_at is null
      or old.email is distinct from new.email;
  end if;

  if v_app_changed and v_slug is not null then
    select t.organization_id into v_organization_id
    from gestor.platform_tenants t
    where t.slug = v_slug;

    if v_organization_id is null then
      raise warning 'app_metadata.tenant_slug % não encontrado para o usuário %', v_slug, new.id;
    elsif v_role_code is null then
      raise warning 'app_metadata.tenant_role ausente para o usuário %: nenhum papel concedido', new.id;
    else
      select r.id into v_role_id
      from gestor.roles r
      where r.organization_id = v_organization_id
        and r.code = v_role_code::citext;

      if v_role_id is null then
        raise warning 'papel % inexistente no tenant %: nada concedido ao usuário %', v_role_code, v_slug, new.id;
      else
        perform gestor_private.grant_organization_role(new.id, v_organization_id, v_role_id, null);
      end if;
    end if;
  end if;

  if new.email_confirmed_at is not null and v_confirmation_changed then
    perform gestor_private.consume_organization_invitations(new.id);
  end if;

  return new;
end;
$$;

-- O gatilho antigo disparava em update de raw_user_meta_data e concedia papel.
drop trigger if exists on_auth_user_created_yatta_tenant on auth.users;

-- Nomes ordenados: o perfil (10) roda antes do vínculo (20) no mesmo evento.
drop trigger if exists yatta_auth_user_10_profile on auth.users;
-- [gestor] gatilho yatta_auth_user_10_profile em auth.users não é criado no banco da EVA:
-- o perfil do GestorFlow nasce junto com o vínculo (gestor_private.ensure_auth_user_profile).

drop trigger if exists gestor_auth_user_membership on auth.users;
create trigger gestor_auth_user_membership
after insert or update of raw_app_meta_data, email_confirmed_at, email on auth.users
for each row execute function gestor_private.handle_auth_user_membership();

-- ---------------------------------------------------------------------------
-- Comandos
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug, email, roleCode, expiresInDays? (1..30, padrão 7), defaultUnitId?}
-- Só service_role ou membro com admin.full na organização. Substitui convite
-- pendente do mesmo e-mail. Se já existe usuário com esse e-mail confirmado,
-- o convite é consumido na hora.
create or replace function gestor.command_create_organization_invitation(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
  v_org_id uuid;
  v_slug text := nullif(btrim(coalesce(input->>'tenantSlug', '')), '');
  v_email text := lower(btrim(coalesce(input->>'email', '')));
  v_role_code text := nullif(btrim(coalesce(input->>'roleCode', '')), '');
  v_days integer;
  v_unit_id uuid;
  v_role_id uuid;
  v_invite gestor.organization_invitations%rowtype;
  v_existing_user uuid;
  v_consumed integer := 0;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  begin
    v_org_id := nullif(input->>'organizationId', '')::uuid;
    v_unit_id := nullif(input->>'defaultUnitId', '')::uuid;
    v_days := coalesce(nullif(input->>'expiresInDays', '')::integer, 7);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'invalid organizationId, defaultUnitId or expiresInDays' using errcode = '22023';
  end;

  if v_org_id is null and v_slug is not null then
    select t.organization_id into v_org_id from gestor.platform_tenants t where t.slug = v_slug;
  end if;
  if v_org_id is null or not exists (select 1 from gestor.organizations o where o.id = v_org_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;

  if not (v_is_service or gestor_private.has_permission(v_org_id, 'admin.full')) then
    raise exception 'Invitation permission required' using errcode = '42501';
  end if;

  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'invalid email' using errcode = '22023';
  end if;
  if v_role_code is null then
    raise exception 'roleCode is required' using errcode = '22023';
  end if;
  if v_days < 1 or v_days > 30 then
    raise exception 'expiresInDays must be between 1 and 30' using errcode = '22023';
  end if;

  select r.id into v_role_id
  from gestor.roles r
  where r.organization_id = v_org_id and r.code = v_role_code::citext;
  if v_role_id is null then
    raise exception 'role not found in organization' using errcode = 'P0002';
  end if;

  if v_unit_id is not null and not exists (
    select 1 from gestor.units u where u.id = v_unit_id and u.organization_id = v_org_id
  ) then
    raise exception 'unit not found in organization' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('org_invitation:' || v_org_id::text || ':' || v_email, 0));

  update gestor.organization_invitations
  set revoked_at = timezone('utc', now()),
      revoked_by = auth.uid()
  where organization_id = v_org_id
    and email = v_email::citext
    and accepted_at is null
    and revoked_at is null;

  insert into gestor.organization_invitations (
    organization_id, email, role_id, default_unit_id, expires_at, created_by, created_via
  ) values (
    v_org_id,
    v_email,
    v_role_id,
    v_unit_id,
    timezone('utc', now()) + make_interval(days => v_days),
    case when v_is_service then null else auth.uid() end,
    case when v_is_service then 'SERVICE' else 'COMMAND' end
  )
  returning * into v_invite;

  select au.id into v_existing_user
  from auth.users au
  where lower(au.email) = v_email
    and au.email_confirmed_at is not null
  limit 1;

  if v_existing_user is not null then
    v_consumed := gestor_private.consume_organization_invitations(v_existing_user);
  end if;

  select * into v_invite from gestor.organization_invitations where id = v_invite.id;

  return jsonb_build_object(
    'invitationId', v_invite.id,
    'organizationId', v_invite.organization_id,
    'email', v_invite.email,
    'roleCode', v_role_code,
    'expiresAt', v_invite.expires_at,
    'accepted', v_invite.accepted_at is not null
  );
end;
$$;

-- input: {invitationId}
create or replace function gestor.command_revoke_organization_invitation(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_invite gestor.organization_invitations%rowtype;
begin
  begin
    v_id := nullif(input->>'invitationId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid invitationId' using errcode = '22023';
  end;

  select * into v_invite from gestor.organization_invitations where id = v_id for update;
  if v_invite.id is null then
    raise exception 'invitation not found' using errcode = 'P0002';
  end if;
  if not (coalesce(auth.role(), '') = 'service_role' or gestor_private.has_permission(v_invite.organization_id, 'admin.full')) then
    raise exception 'Invitation permission required' using errcode = '42501';
  end if;
  if v_invite.accepted_at is not null then
    raise exception 'invitation already accepted' using errcode = '55000';
  end if;

  if v_invite.revoked_at is null then
    update gestor.organization_invitations
    set revoked_at = timezone('utc', now()), revoked_by = auth.uid()
    where id = v_id
    returning * into v_invite;
  end if;

  return jsonb_build_object('invitationId', v_invite.id, 'revokedAt', v_invite.revoked_at);
end;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.grant_organization_role(uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.consume_organization_invitations(uuid) from public, anon, authenticated;
revoke all on function gestor_private.handle_new_auth_user() from public, anon, authenticated;
revoke all on function gestor_private.handle_auth_user_membership() from public, anon, authenticated;
grant execute on function gestor_private.grant_organization_role(uuid, uuid, uuid, uuid) to service_role;
grant execute on function gestor_private.consume_organization_invitations(uuid) to service_role;

revoke all on function gestor.command_create_organization_invitation(jsonb) from public, anon;
revoke all on function gestor.command_revoke_organization_invitation(jsonb) from public, anon;
grant execute on function gestor.command_create_organization_invitation(jsonb) to authenticated, service_role;
grant execute on function gestor.command_revoke_organization_invitation(jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Diagnóstico (não remove nada): vínculos cujo usuário traz tenant_slug no
-- user_metadata do mesmo tenant, ou seja, possivelmente criados pelo caminho
-- antigo. Revise-os manualmente.
-- ---------------------------------------------------------------------------
do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from gestor.organization_memberships m
  join auth.users au on au.id = m.profile_id
  join gestor.platform_tenants t on t.organization_id = m.organization_id
  where au.raw_user_meta_data->>'gestor_tenant_slug' = t.slug;

  if v_count > 0 then
    raise warning '% vínculo(s) possivelmente criados por user_metadata.tenant_slug (202609200010); revise.', v_count;
  end if;
end;
$$;

commit;

reset search_path;
