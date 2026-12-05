-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180050_staff_access.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Frente L34: acessos da equipe (lista, troca de papel, desligar e religar).
--
-- Constrói em cima de 202610170023 (convites em gestor.organization_invitations
-- e command_create/revoke_organization_invitation). Não mexe nos gatilhos de
-- auth.users nem no corpo das funções da 0023: acrescenta o que faltava para o
-- administrador da empresa cuidar da equipe sem acesso direto ao banco e tira
-- de authenticated o execute de command_create_organization_invitation (aceite
-- na hora), que fica só para o service_role.
--
--   * gestor.query_can_manage_staff_access: diz se o usuário logado pode
--     gerenciar acessos (admin.full) na organização. Usado pelo menu.
--   * gestor.query_staff_access: membros (nome, e-mail, situação, papéis),
--     convites pendentes e papéis da organização. Só admin.full.
--   * gestor.command_change_staff_role: troca o papel de um membro.
--   * gestor.command_set_staff_access_status: desliga (SUSPENDED) ou religa
--     (ACTIVE) um membro. Nada é apagado: o vínculo e o histórico ficam.
--   * gestor.command_invite_staff, gestor.query_my_staff_invitations e
--     gestor.command_accept_staff_invitation: convite que só vale com o aceite
--     da pessoa (ver a seção "Convite pela tela" abaixo).
--
-- Travas: ninguém troca o próprio papel nem se desliga; a empresa nunca fica
-- sem pelo menos um administrador ativo; vínculo ENDED não volta por aqui.
-- Toda mudança grava gestor.audit_logs (STATE_TRANSITION).
begin;

-- ---------------------------------------------------------------------------
-- Auxiliares internos
-- ---------------------------------------------------------------------------

-- Resolve {organizationId | tenantSlug} para o id da organização.
create or replace function gestor_private.staff_access_organization(input jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org_id uuid;
  v_slug text := nullif(btrim(coalesce(input->>'tenantSlug', '')), '');
  v_slug_org uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;

  begin
    v_org_id := nullif(input->>'organizationId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid organizationId' using errcode = '22023';
  end;

  if v_slug is not null then
    select t.organization_id into v_slug_org
    from gestor.platform_tenants t
    where t.slug = v_slug;
    if v_slug_org is null then
      raise exception 'organization not found' using errcode = 'P0002';
    end if;
    if v_org_id is not null and v_org_id <> v_slug_org then
      raise exception 'organization not found' using errcode = 'P0002';
    end if;
    v_org_id := v_slug_org;
  end if;

  if v_org_id is null or not exists (select 1 from gestor.organizations o where o.id = v_org_id) then
    raise exception 'organization not found' using errcode = 'P0002';
  end if;

  return v_org_id;
end;
$$;

-- Papel concede admin.full?
create or replace function gestor_private.role_has_admin(target_role_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from gestor.role_permissions rp
    join gestor.permissions p on p.id = rp.permission_id
    where rp.role_id = target_role_id
      and p.code = 'admin.full'
  );
$$;

-- Administradores ativos da organização, exceto o vínculo informado.
create or replace function gestor_private.other_active_admins(target_organization_id uuid, excluded_membership_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(distinct m.id)::integer
  from gestor.organization_memberships m
  join gestor.membership_roles mr on mr.membership_id = m.id
  where m.organization_id = target_organization_id
    and m.status = 'ACTIVE'
    and m.id <> excluded_membership_id
    and gestor_private.role_has_admin(mr.role_id);
$$;

-- Pode gerenciar a equipe: service_role ou membro ativo com admin.full.
create or replace function gestor_private.can_manage_staff_access(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.role(), '') = 'service_role'
    or gestor_private.has_permission(target_organization_id, 'admin.full');
$$;

-- ---------------------------------------------------------------------------
-- Consultas
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug}. Nunca lança por falta de permissão:
-- responde false, para o menu não precisar tratar erro.
create or replace function gestor.query_can_manage_staff_access(input jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org_id uuid;
begin
  begin
    v_org_id := gestor_private.staff_access_organization(input);
  exception when others then
    return false;
  end;
  return gestor_private.can_manage_staff_access(v_org_id);
end;
$$;

-- input: {organizationId | tenantSlug}
create or replace function gestor.query_staff_access(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org_id uuid := gestor_private.staff_access_organization(input);
  v_members jsonb;
  v_invitations jsonb;
  v_roles jsonb;
begin
  if not gestor_private.can_manage_staff_access(v_org_id) then
    raise exception 'Staff access permission required' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(row_data order by sort_status, sort_name), '[]'::jsonb)
  into v_members
  from (
    select
      jsonb_build_object(
        'membershipId', m.id,
        'profileId', m.profile_id,
        'fullName', coalesce(nullif(p.display_name, ''), p.full_name),
        'email', au.email,
        'status', m.status,
        'joinedAt', m.joined_at,
        'endedAt', m.ended_at,
        'isSelf', m.profile_id = auth.uid(),
        'roles', coalesce((
          select jsonb_agg(jsonb_build_object(
              'code', r.code::text,
              'name', r.name,
              'isAdmin', gestor_private.role_has_admin(r.id)
            ) order by r.code)
          from gestor.membership_roles mr
          join gestor.roles r on r.id = mr.role_id
          where mr.membership_id = m.id
        ), '[]'::jsonb)
      ) as row_data,
      case m.status when 'ACTIVE' then 0 when 'INVITED' then 1 when 'SUSPENDED' then 2 else 3 end as sort_status,
      lower(coalesce(p.full_name, au.email, '')) as sort_name
    from gestor.organization_memberships m
    join gestor.profiles p on p.id = m.profile_id
    left join auth.users au on au.id = m.profile_id
    where m.organization_id = v_org_id
  ) members;

  select coalesce(jsonb_agg(jsonb_build_object(
      'invitationId', i.id,
      'email', i.email::text,
      'roleCode', r.code::text,
      'roleName', r.name,
      'expiresAt', i.expires_at,
      'createdAt', i.created_at,
      'expired', i.expires_at <= timezone('utc', now())
    ) order by i.created_at desc), '[]'::jsonb)
  into v_invitations
  from gestor.organization_invitations i
  join gestor.roles r on r.id = i.role_id
  where i.organization_id = v_org_id
    and i.accepted_at is null
    and i.revoked_at is null;

  select coalesce(jsonb_agg(jsonb_build_object(
      'code', r.code::text,
      'name', r.name,
      'isAdmin', gestor_private.role_has_admin(r.id)
    ) order by r.name), '[]'::jsonb)
  into v_roles
  from gestor.roles r
  where r.organization_id = v_org_id;

  return jsonb_build_object(
    'organizationId', v_org_id,
    'members', v_members,
    'invitations', v_invitations,
    'roles', v_roles
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Comandos
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug, membershipId, roleCode, reason?}
-- Substitui os papéis do membro pelo papel informado.
create or replace function gestor.command_change_staff_role(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org_id uuid := gestor_private.staff_access_organization(input);
  v_membership_id uuid;
  v_role_code text := nullif(btrim(coalesce(input->>'roleCode', '')), '');
  v_reason text := left(nullif(btrim(coalesce(input->>'reason', '')), ''), 300);
  v_membership gestor.organization_memberships%rowtype;
  v_role_id uuid;
  v_old_roles text[];
  v_was_admin boolean;
begin
  if not gestor_private.can_manage_staff_access(v_org_id) then
    raise exception 'Staff access permission required' using errcode = '42501';
  end if;

  begin
    v_membership_id := nullif(input->>'membershipId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid membershipId' using errcode = '22023';
  end;
  if v_membership_id is null then
    raise exception 'membershipId is required' using errcode = '22023';
  end if;
  if v_role_code is null then
    raise exception 'roleCode is required' using errcode = '22023';
  end if;

  -- Serializa mudanças de equipe da organização (trava do último admin).
  perform pg_advisory_xact_lock(hashtextextended('staff_access:' || v_org_id::text, 0));

  select * into v_membership
  from gestor.organization_memberships m
  where m.id = v_membership_id and m.organization_id = v_org_id
  for update;
  if v_membership.id is null then
    raise exception 'membership not found' using errcode = 'P0002';
  end if;
  if v_membership.profile_id = auth.uid() then
    raise exception 'staff_access:self_change' using errcode = '55000';
  end if;
  if v_membership.status = 'ENDED' then
    raise exception 'staff_access:membership_ended' using errcode = '55000';
  end if;

  select r.id into v_role_id
  from gestor.roles r
  where r.organization_id = v_org_id and lower(r.code::text) = lower(v_role_code);
  if v_role_id is null then
    raise exception 'role not found in organization' using errcode = 'P0002';
  end if;

  select coalesce(array_agg(r.code::text order by r.code), '{}'), coalesce(bool_or(gestor_private.role_has_admin(r.id)), false)
  into v_old_roles, v_was_admin
  from gestor.membership_roles mr
  join gestor.roles r on r.id = mr.role_id
  where mr.membership_id = v_membership.id;

  if v_was_admin
     and v_membership.status = 'ACTIVE'
     and not gestor_private.role_has_admin(v_role_id)
     and gestor_private.other_active_admins(v_org_id, v_membership.id) = 0 then
    raise exception 'staff_access:last_admin' using errcode = '55000';
  end if;

  delete from gestor.membership_roles mr
  where mr.membership_id = v_membership.id and mr.role_id <> v_role_id;
  insert into gestor.membership_roles (membership_id, role_id)
  values (v_membership.id, v_role_id)
  on conflict do nothing;

  update gestor.organization_memberships
  set updated_at = timezone('utc', now())
  where id = v_membership.id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
  ) values (
    v_org_id,
    auth.uid(),
    'COMMAND',
    'organization_memberships',
    v_membership.id::text,
    'STATE_TRANSITION',
    jsonb_build_object(
      'action', 'STAFF_ROLE_CHANGED',
      'profileId', v_membership.profile_id,
      'fromRoles', to_jsonb(v_old_roles),
      'toRole', v_role_code,
      'reason', v_reason
    )
  );

  return jsonb_build_object(
    'membershipId', v_membership.id,
    'roleCode', (select r.code::text from gestor.roles r where r.id = v_role_id),
    'status', v_membership.status
  );
end;
$$;

-- input: {organizationId | tenantSlug, membershipId, status: SUSPENDED|ACTIVE, reason?}
-- SUSPENDED = desligar (o acesso para na hora, pois toda permissão exige
-- vínculo ACTIVE). ACTIVE = religar um vínculo suspenso.
create or replace function gestor.command_set_staff_access_status(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org_id uuid := gestor_private.staff_access_organization(input);
  v_membership_id uuid;
  v_status text := upper(btrim(coalesce(input->>'status', '')));
  v_reason text := left(nullif(btrim(coalesce(input->>'reason', '')), ''), 300);
  v_membership gestor.organization_memberships%rowtype;
  v_is_admin boolean;
  v_email text;
  v_revoked integer := 0;
begin
  if not gestor_private.can_manage_staff_access(v_org_id) then
    raise exception 'Staff access permission required' using errcode = '42501';
  end if;

  begin
    v_membership_id := nullif(input->>'membershipId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid membershipId' using errcode = '22023';
  end;
  if v_membership_id is null then
    raise exception 'membershipId is required' using errcode = '22023';
  end if;
  if v_status not in ('SUSPENDED', 'ACTIVE') then
    raise exception 'status must be SUSPENDED or ACTIVE' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('staff_access:' || v_org_id::text, 0));

  select * into v_membership
  from gestor.organization_memberships m
  where m.id = v_membership_id and m.organization_id = v_org_id
  for update;
  if v_membership.id is null then
    raise exception 'membership not found' using errcode = 'P0002';
  end if;
  if v_membership.profile_id = auth.uid() then
    raise exception 'staff_access:self_change' using errcode = '55000';
  end if;
  if v_membership.status = 'ENDED' then
    raise exception 'staff_access:membership_ended' using errcode = '55000';
  end if;

  if v_membership.status = v_status then
    return jsonb_build_object('membershipId', v_membership.id, 'status', v_membership.status, 'changed', false);
  end if;

  if v_status = 'SUSPENDED' then
    select coalesce(bool_or(gestor_private.role_has_admin(mr.role_id)), false) into v_is_admin
    from gestor.membership_roles mr
    where mr.membership_id = v_membership.id;

    if v_is_admin and v_membership.status = 'ACTIVE'
       and gestor_private.other_active_admins(v_org_id, v_membership.id) = 0 then
      raise exception 'staff_access:last_admin' using errcode = '55000';
    end if;

    -- Convite pendente para o mesmo e-mail nesta empresa perde o efeito.
    select au.email into v_email from auth.users au where au.id = v_membership.profile_id;
    if v_email is not null then
      update gestor.organization_invitations i
      set revoked_at = timezone('utc', now()), revoked_by = auth.uid()
      where i.organization_id = v_org_id
        and lower(i.email::text) = lower(v_email)
        and i.accepted_at is null
        and i.revoked_at is null;
      get diagnostics v_revoked = row_count;
    end if;
  elsif v_membership.status <> 'SUSPENDED' then
    -- Só vínculo suspenso é religado aqui (INVITED segue o fluxo do convite).
    raise exception 'staff_access:not_suspended' using errcode = '55000';
  end if;

  update gestor.organization_memberships
  set status = v_status,
      updated_at = timezone('utc', now())
  where id = v_membership.id
  returning * into v_membership;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
  ) values (
    v_org_id,
    auth.uid(),
    'COMMAND',
    'organization_memberships',
    v_membership.id::text,
    'STATE_TRANSITION',
    jsonb_build_object(
      'action', case when v_status = 'SUSPENDED' then 'STAFF_ACCESS_SUSPENDED' else 'STAFF_ACCESS_REACTIVATED' end,
      'profileId', v_membership.profile_id,
      'status', v_status,
      'revokedInvitations', v_revoked,
      'reason', v_reason
    )
  );

  return jsonb_build_object('membershipId', v_membership.id, 'status', v_membership.status, 'changed', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- Convite pela tela (sem aceite automático) e aceite pelo próprio convidado
-- ---------------------------------------------------------------------------
--
-- O comando de 202610170023 consome o convite na hora quando o e-mail já tem
-- conta confirmada (em qualquer empresa do projeto). Pela tela isso faria o
-- administrador descobrir que a conta existe, ver o nome dela na lista e pôr a
-- pessoa na empresa sem o aceite dela. Por isso:
--   * gestor.command_invite_staff: convite do administrador. Fica PENDENTE até
--     a pessoa aceitar (link do e-mail). Recusa e-mail de quem já está na
--     equipe (ativo, desligado ou encerrado), em vez de acumular papel.
--   * gestor.query_my_staff_invitations / gestor.command_accept_staff_invitation:
--     o próprio convidado, logado com o e-mail confirmado, vê e aceita.
--   * gestor.command_create_organization_invitation (0023) passa a ser só do
--     service_role (provisionamento e seed, que dependem do aceite na hora).
--     A função não muda; só o direito de execução de authenticated sai.
-- Contas novas (ou não confirmadas) seguem a 0023: ao confirmar o e-mail pelo
-- link do convite, o gatilho consome o convite.

-- input: {organizationId | tenantSlug, email, roleCode, expiresInDays? (1..30, padrão 7)}
create or replace function gestor.command_invite_staff(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org_id uuid := gestor_private.staff_access_organization(input);
  v_email text := lower(btrim(coalesce(input->>'email', '')));
  v_role_code text := nullif(btrim(coalesce(input->>'roleCode', '')), '');
  v_days integer;
  v_role_id uuid;
  v_member_status text;
  v_invite gestor.organization_invitations%rowtype;
begin
  if not gestor_private.can_manage_staff_access(v_org_id) then
    raise exception 'Staff access permission required' using errcode = '42501';
  end if;

  begin
    v_days := coalesce(nullif(input->>'expiresInDays', '')::integer, 7);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'invalid expiresInDays' using errcode = '22023';
  end;
  if v_days < 1 or v_days > 30 then
    raise exception 'expiresInDays must be between 1 and 30' using errcode = '22023';
  end if;
  if length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'invalid email' using errcode = '22023';
  end if;
  if v_role_code is null then
    raise exception 'roleCode is required' using errcode = '22023';
  end if;

  select r.id into v_role_id
  from gestor.roles r
  where r.organization_id = v_org_id and lower(r.code::text) = lower(v_role_code);
  if v_role_id is null then
    raise exception 'role not found in organization' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('staff_access:' || v_org_id::text, 0));

  -- Só olha vínculos DESTA empresa (que o administrador já vê na lista).
  select m.status into v_member_status
  from gestor.organization_memberships m
  join auth.users au on au.id = m.profile_id
  where m.organization_id = v_org_id
    and lower(au.email::text) = v_email
  order by case m.status when 'ACTIVE' then 0 when 'INVITED' then 1 when 'SUSPENDED' then 2 else 3 end
  limit 1;
  if v_member_status in ('ACTIVE', 'INVITED') then
    raise exception 'staff_access:already_member' using errcode = '55000';
  elsif v_member_status = 'SUSPENDED' then
    raise exception 'staff_access:member_suspended' using errcode = '55000';
  elsif v_member_status = 'ENDED' then
    raise exception 'staff_access:invite_ended' using errcode = '55000';
  end if;

  -- Um convite novo substitui o pendente do mesmo e-mail nesta empresa.
  update gestor.organization_invitations i
  set revoked_at = timezone('utc', now()), revoked_by = auth.uid()
  where i.organization_id = v_org_id
    and lower(i.email::text) = v_email
    and i.accepted_at is null
    and i.revoked_at is null;

  insert into gestor.organization_invitations (
    organization_id, email, role_id, expires_at, created_by, created_via
  ) values (
    v_org_id,
    v_email,
    v_role_id,
    timezone('utc', now()) + make_interval(days => v_days),
    auth.uid(),
    case when coalesce(auth.role(), '') = 'service_role' then 'SERVICE' else 'COMMAND' end
  )
  returning * into v_invite;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
  ) values (
    v_org_id,
    auth.uid(),
    'COMMAND',
    'organization_invitations',
    v_invite.id::text,
    'STATE_TRANSITION',
    jsonb_build_object('action', 'STAFF_INVITED', 'roleCode', v_role_code, 'expiresInDays', v_days)
  );

  -- Sem campo "accepted": a resposta é a mesma, tenha ou não conta.
  return jsonb_build_object(
    'invitationId', v_invite.id,
    'email', v_invite.email::text,
    'roleCode', (select r.code::text from gestor.roles r where r.id = v_role_id),
    'expiresAt', v_invite.expires_at
  );
end;
$$;

-- Convites pendentes do próprio usuário (e-mail confirmado), para a tela de aceite.
create or replace function gestor.query_my_staff_invitations()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_email text;
  v_result jsonb;
begin
  select lower(au.email::text) into v_email
  from auth.users au
  where au.id = auth.uid()
    and au.email_confirmed_at is not null;
  if v_email is null then
    return '[]'::jsonb;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'invitationId', i.id,
      'organizationName', coalesce(nullif(o.trade_name, ''), o.legal_name),
      'roleName', r.name,
      'expiresAt', i.expires_at
    ) order by i.created_at), '[]'::jsonb)
  into v_result
  from gestor.organization_invitations i
  join gestor.organizations o on o.id = i.organization_id
  join gestor.roles r on r.id = i.role_id
  where lower(i.email::text) = v_email
    and i.accepted_at is null
    and i.revoked_at is null
    and i.expires_at > timezone('utc', now());

  return v_result;
end;
$$;

-- input: {invitationId}. Só o dono do e-mail confirmado aceita.
create or replace function gestor.command_accept_staff_invitation(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_id uuid;
  v_invite gestor.organization_invitations%rowtype;
  v_member_status text;
  v_membership_id uuid;
begin
  if v_uid is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'input must be an object' using errcode = '22023';
  end if;
  begin
    v_id := nullif(input->>'invitationId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'invalid invitationId' using errcode = '22023';
  end;

  select lower(au.email::text) into v_email
  from auth.users au
  where au.id = v_uid and au.email_confirmed_at is not null;

  select * into v_invite
  from gestor.organization_invitations i
  where i.id = v_id
  for update;

  -- Convite de outro e-mail responde igual a inexistente.
  if v_invite.id is null or v_email is null or lower(v_invite.email::text) <> v_email then
    raise exception 'invitation not found' using errcode = 'P0002';
  end if;
  if v_invite.accepted_at is not null then
    raise exception 'invitation already accepted' using errcode = '55000';
  end if;
  if v_invite.revoked_at is not null or v_invite.expires_at <= timezone('utc', now()) then
    raise exception 'staff_access:invitation_expired' using errcode = '55000';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('staff_access:' || v_invite.organization_id::text, 0));

  select m.status into v_member_status
  from gestor.organization_memberships m
  where m.organization_id = v_invite.organization_id and m.profile_id = v_uid;
  if v_member_status in ('SUSPENDED', 'ENDED') then
    -- Não acumula papel em acesso desligado: quem religa é o administrador.
    raise exception 'staff_access:member_inactive' using errcode = '55000';
  end if;

  v_membership_id := gestor_private.grant_organization_role(
    v_uid, v_invite.organization_id, v_invite.role_id, v_invite.default_unit_id
  );
  update gestor.organization_invitations
  set accepted_at = timezone('utc', now()), accepted_by = v_uid
  where id = v_invite.id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, metadata
  ) values (
    v_invite.organization_id,
    v_uid,
    'COMMAND',
    'organization_memberships',
    v_membership_id::text,
    'STATE_TRANSITION',
    jsonb_build_object('action', 'STAFF_INVITATION_ACCEPTED', 'invitationId', v_invite.id)
  );

  return jsonb_build_object(
    'invitationId', v_invite.id,
    'membershipId', v_membership_id,
    'tenantSlug', (
      select t.slug from gestor.platform_tenants t
      where t.organization_id = v_invite.organization_id
      limit 1
    )
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.staff_access_organization(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.role_has_admin(uuid) from public, anon, authenticated;
revoke all on function gestor_private.other_active_admins(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.can_manage_staff_access(uuid) from public, anon, authenticated;
grant execute on function gestor_private.staff_access_organization(jsonb) to service_role;
grant execute on function gestor_private.role_has_admin(uuid) to service_role;
grant execute on function gestor_private.other_active_admins(uuid, uuid) to service_role;
grant execute on function gestor_private.can_manage_staff_access(uuid) to service_role;

revoke all on function gestor.query_can_manage_staff_access(jsonb) from public, anon;
revoke all on function gestor.query_staff_access(jsonb) from public, anon;
revoke all on function gestor.command_change_staff_role(jsonb) from public, anon;
revoke all on function gestor.command_set_staff_access_status(jsonb) from public, anon;
grant execute on function gestor.query_can_manage_staff_access(jsonb) to authenticated, service_role;
grant execute on function gestor.query_staff_access(jsonb) to authenticated, service_role;
grant execute on function gestor.command_change_staff_role(jsonb) to authenticated, service_role;
grant execute on function gestor.command_set_staff_access_status(jsonb) to authenticated, service_role;

revoke all on function gestor.command_invite_staff(jsonb) from public, anon;
revoke all on function gestor.query_my_staff_invitations() from public, anon;
revoke all on function gestor.command_accept_staff_invitation(jsonb) from public, anon;
grant execute on function gestor.command_invite_staff(jsonb) to authenticated, service_role;
grant execute on function gestor.query_my_staff_invitations() to authenticated, service_role;
grant execute on function gestor.command_accept_staff_invitation(jsonb) to authenticated, service_role;

-- Aceite na hora (0023) fica só para o backend: provisionamento e seed usam
-- service_role. O administrador convida pela tela com command_invite_staff.
revoke execute on function gestor.command_create_organization_invitation(jsonb) from authenticated;
grant execute on function gestor.command_create_organization_invitation(jsonb) to service_role;

commit;

reset search_path;
