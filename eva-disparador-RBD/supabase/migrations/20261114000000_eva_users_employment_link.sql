-- Gestão de usuários do C-Level: PAP (vendedor externo) e vínculo trabalhista por usuário.
--
-- Pedido do dono (09/11): todo vendedor pode fazer PAP, mas quem liga é o C-Level, no cadastro de
-- cada um; e cada usuário, mesmo dentro de franquia, tem o vínculo (PJ, CLT ou MEI) visível ao
-- C-Level, porque a EVA responde subsidiariamente em ação trabalhista da franquia. A franquia vê os
-- próprios usuários, mas não altera. O vendedor pode ter mais de um módulo ativo.
--
-- Módulos de um usuário numa empresa (já existem e são independentes; nada aqui os junta):
--   * papel da empresa: public.crm_empresa_members.role (seller, supervisor, gestor...);
--   * perfil de vendedor: private.eva_sales_seller_profiles (interno/home office);
--   * PAP: o mesmo perfil com work_mode = 'field', que é o que private.eva_sale_audit_applies lê
--     (20261113600000). Supervisor + vendedor + PAP = papel supervisor + perfil com work_mode field.
--
-- O que muda (aditivo; flag nova desligada):
--   1. Flag eva.users_employment_link (OFF; dono: Ederson).
--   2. private.eva_user_employment_links: vínculo atual por (empresa, usuário): tipo CLT/PJ/MEI
--      (os mesmos tipos do financeiro; estágio não existe no código e não foi inventado), data de
--      início, CNPJ (só PJ/MEI), quem alterou e quando.
--   3. private.eva_user_work_link_events: histórico só de inclusão (antes/depois, motivo, quem, quando)
--      de toda alteração de PAP e de vínculo; update/delete bloqueados por gatilho.
--   4. RPCs public (DEFINER, search_path vazio, GRANT só authenticated/service_role):
--      eva_user_work_profile_list (C-Level: qualquer empresa; franquia: só a própria, com org.manage),
--      eva_user_work_history (mesma regra de leitura),
--      eva_user_field_mode_set e eva_user_employment_set (só o C-Level dono).
--
-- O que NÃO muda: private.eva_sales_seller_profiles.employment_type (usado no fechamento de comissão,
-- 20261015060400) não é tocado; a listagem devolve os dois para a tela avisar divergência. A regra da
-- auditoria (eva_sale_audit_applies) não muda: ligar o PAP só grava work_mode = 'field'. Desligar volta
-- à modalidade anterior (internal ou home_office). Sem perfil de vendedor na empresa, o PAP é recusado
-- (criar perfil mexe em distribuição e comissão). Não toca provedor, segredo, Edge Function, pg_cron
-- nem runtime env.
-- Rollback: forward-fix (flag OFF esconde a tela e trava as RPCs).

begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.users_employment_link', false)
on conflict (flag_key) do nothing;

-- ── 2. Vínculo trabalhista atual ─────────────────────────────────────────────────────────
create table if not exists private.eva_user_employment_links (
  empresa_id uuid not null references public.crm_empresas(id),
  user_id uuid not null references auth.users(id),
  employment_type text not null,
  started_at date not null,
  cnpj_digits text,
  updated_by uuid not null references auth.users(id),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, user_id),
  constraint eva_user_employment_links_type_check check (employment_type in ('CLT', 'PJ', 'MEI')),
  constraint eva_user_employment_links_cnpj_check check (
    cnpj_digits is null or (cnpj_digits ~ '^[0-9]{14}$' and employment_type in ('PJ', 'MEI')))
);
comment on table private.eva_user_employment_links is
  'Vínculo trabalhista atual do usuário na empresa (CLT/PJ/MEI). Só as RPCs eva_user_* gravam e leem.';
alter table private.eva_user_employment_links enable row level security;
revoke all on table private.eva_user_employment_links from public, anon, authenticated;
grant select on table private.eva_user_employment_links to service_role;

-- ── 3. Histórico auditado (só inclusão) ──────────────────────────────────────────────────
create table if not exists private.eva_user_work_link_events (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  empresa_id uuid not null references public.crm_empresas(id),
  user_id uuid not null references auth.users(id),
  kind text not null,
  before_state jsonb,
  after_state jsonb not null,
  reason text,
  actor_user_id uuid not null references auth.users(id),
  created_at timestamptz not null default clock_timestamp(),
  constraint eva_user_work_link_events_kind_check check (kind in ('field_mode', 'employment'))
);
comment on table private.eva_user_work_link_events is
  'Histórico só de inclusão das alterações de PAP e vínculo trabalhista (eva_user_field_mode_set e eva_user_employment_set).';
create index if not exists eva_user_work_link_events_user_idx
  on private.eva_user_work_link_events (empresa_id, user_id, seq desc);
alter table private.eva_user_work_link_events enable row level security;
revoke all on table private.eva_user_work_link_events from public, anon, authenticated;
grant select on table private.eva_user_work_link_events to service_role;

create or replace function private.eva_user_work_link_events_immutable()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
begin
  raise exception 'O histórico de vínculo é só de inclusão.' using errcode = '42501';
end;
$fn$;
revoke all on function private.eva_user_work_link_events_immutable()
  from public, anon, authenticated, service_role;
drop trigger if exists eva_user_work_link_events_immutable on private.eva_user_work_link_events;
create trigger eva_user_work_link_events_immutable
  before update or delete on private.eva_user_work_link_events
  for each row execute function private.eva_user_work_link_events_immutable();
drop trigger if exists eva_user_work_link_events_no_truncate on private.eva_user_work_link_events;
create trigger eva_user_work_link_events_no_truncate
  before truncate on private.eva_user_work_link_events
  for each statement execute function private.eva_user_work_link_events_immutable();

-- ── 4. Guardas (private, sem EXECUTE para os papéis da API) ──────────────────────────────
-- Leitura: C-Level dono (qualquer empresa) ou membro ativo com org.manage na própria empresa
-- (franquia). A capacidade é lida direto de eva_effective_capabilities, sem o atalho de service_role
-- que private.eva_has_capability tem.
create or replace function private.eva_user_work_can_read(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select (select auth.uid()) is not null
     and p_empresa_id is not null
     and private.eva_chips_flag(p_empresa_id, 'eva.users_employment_link')
     and (private.eva_is_c_level_owner((select auth.uid()))
       or (exists (select 1 from public.crm_empresa_members m
                    where m.empresa_id = p_empresa_id and m.user_id = (select auth.uid()) and m.active)
           and 'org.manage' = any (private.eva_effective_capabilities(p_empresa_id, (select auth.uid())))));
$fn$;
revoke all on function private.eva_user_work_can_read(uuid)
  from public, anon, authenticated, service_role;

-- Escrita: só o C-Level dono, com a flag ligada na empresa e o usuário membro dela.
create or replace function private.eva_user_work_assert_write(p_empresa_id uuid, p_user_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para alterar o cadastro.' using errcode = '42501';
  end if;
  -- C-Level antes da flag: quem não é C-Level não descobre se a flag está ligada.
  if not private.eva_is_c_level_owner(v_uid) then
    raise exception 'Só o C-Level altera PAP e vínculo trabalhista.' using errcode = '42501',
      hint = 'c_level_only';
  end if;
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.users_employment_link') then
    raise exception 'Recurso desligado nesta empresa.' using errcode = '0A000', hint = 'flag_off';
  end if;
  if p_user_id is null or not exists (
    select 1 from public.crm_empresa_members m
     where m.empresa_id = p_empresa_id and m.user_id = p_user_id) then
    raise exception 'Usuário não pertence a esta empresa.' using errcode = '22023', hint = 'not_member';
  end if;
  return v_uid;
end;
$fn$;
revoke all on function private.eva_user_work_assert_write(uuid, uuid)
  from public, anon, authenticated, service_role;

-- ── 5. Leitura ───────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): perfil de vendedor, vínculo e histórico ficam em private, fora do
-- alcance do authenticated. O corpo confere login, flag e C-Level ou org.manage na própria empresa
-- (private.eva_user_work_can_read) e só devolve membros da empresa pedida.
create or replace function public.eva_user_work_profile_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid := (select auth.uid());
  v_users jsonb;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para ver o cadastro.' using errcode = '42501';
  end if;
  if not private.eva_user_work_can_read(p_empresa_id) then
    raise exception 'Sem acesso a esta empresa.' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'userId', m.user_id,
      'name', profile.name,
      'email', profile.email,
      'role', m.role::text,
      'active', coalesce(m.active, false) and coalesce(profile.active, false),
      'hasSellerProfile', seller.seller_user_id is not null,
      'sellerActive', coalesce(seller.active, false),
      'workMode', seller.work_mode,
      'fieldEnabled', coalesce(seller.work_mode = 'field', false),
      'commissionEmploymentType', seller.employment_type,
      'employment', case when link.user_id is null then null else jsonb_build_object(
        'type', link.employment_type,
        'startedAt', link.started_at,
        'cnpj', link.cnpj_digits,
        'updatedAt', link.updated_at,
        'updatedBy', link.updated_by,
        'updatedByName', editor.name) end
    ) order by lower(coalesce(profile.name, profile.email, '')), m.user_id), '[]'::jsonb)
    into v_users
    from public.crm_empresa_members m
    left join public.profiles profile on profile.id = m.user_id
    left join private.eva_sales_seller_profiles seller
      on seller.empresa_id = m.empresa_id and seller.seller_user_id = m.user_id
    left join private.eva_user_employment_links link
      on link.empresa_id = m.empresa_id and link.user_id = m.user_id
    left join public.profiles editor on editor.id = link.updated_by
   where m.empresa_id = p_empresa_id;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'canEdit', private.eva_is_c_level_owner(v_uid),
    'users', v_users);
end;
$fn$;
revoke all on function public.eva_user_work_profile_list(uuid) from public, anon;
grant execute on function public.eva_user_work_profile_list(uuid) to authenticated, service_role;

-- SECURITY DEFINER (justificativa): o histórico fica em private; mesma regra de leitura da listagem.
create or replace function public.eva_user_work_history(p_empresa_id uuid, p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $fn$
begin
  if (select auth.uid()) is null then
    raise exception 'Você precisa entrar para ver o histórico.' using errcode = '42501';
  end if;
  if not private.eva_user_work_can_read(p_empresa_id) then
    raise exception 'Sem acesso a esta empresa.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'id', ev.id,
        'kind', ev.kind,
        'before', ev.before_state,
        'after', ev.after_state,
        'reason', ev.reason,
        'actorUserId', ev.actor_user_id,
        'actorName', actor.name,
        'createdAt', ev.created_at
      ) order by ev.seq desc)
      from private.eva_user_work_link_events ev
      left join public.profiles actor on actor.id = ev.actor_user_id
     where ev.empresa_id = p_empresa_id and ev.user_id = p_user_id), '[]'::jsonb);
end;
$fn$;
revoke all on function public.eva_user_work_history(uuid, uuid) from public, anon;
grant execute on function public.eva_user_work_history(uuid, uuid) to authenticated, service_role;

-- ── 6. Escrita (só C-Level) ──────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava em private.eva_sales_seller_profiles e no histórico, que o
-- authenticated não alcança. private.eva_user_work_assert_write confere login, flag, C-Level dono e
-- que o usuário é membro da empresa; a franquia recebe 42501.
create or replace function public.eva_user_field_mode_set(
  p_empresa_id uuid, p_user_id uuid, p_enabled boolean, p_reason text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid;
  v_profile private.eva_sales_seller_profiles;
  v_previous text;
  v_next text;
begin
  v_uid := private.eva_user_work_assert_write(p_empresa_id, p_user_id);
  -- Serializa gravações do mesmo usuário (o primeiro vínculo ainda não tem linha para travar).
  perform pg_advisory_xact_lock(hashtextextended('eva_user_work:' || p_empresa_id::text || ':' || p_user_id::text, 0));
  if p_enabled is null then
    raise exception 'Informe se o PAP fica ligado ou desligado.' using errcode = '22023', hint = 'invalid_value';
  end if;
  select * into v_profile from private.eva_sales_seller_profiles
   where empresa_id = p_empresa_id and seller_user_id = p_user_id
   for update;
  if not found then
    raise exception 'Este usuário não tem perfil de vendedor nesta empresa.' using errcode = '22023',
      hint = 'seller_profile_missing';
  end if;
  if p_enabled then
    v_next := 'field';
  elsif v_profile.work_mode <> 'field' then
    v_next := v_profile.work_mode;
  else
    -- Volta à modalidade anterior ao último "ligar" (interno por padrão).
    select ev.before_state ->> 'workMode' into v_previous
      from private.eva_user_work_link_events ev
     where ev.empresa_id = p_empresa_id and ev.user_id = p_user_id and ev.kind = 'field_mode'
       and ev.after_state ->> 'workMode' = 'field'
     order by ev.seq desc
     limit 1;
    v_next := case when v_previous in ('internal', 'home_office') then v_previous else 'internal' end;
  end if;
  if v_next = v_profile.work_mode then
    return jsonb_build_object('status', 'unchanged', 'userId', p_user_id,
      'workMode', v_next, 'fieldEnabled', v_next = 'field');
  end if;
  update private.eva_sales_seller_profiles
     set work_mode = v_next
   where empresa_id = p_empresa_id and seller_user_id = p_user_id;
  insert into private.eva_user_work_link_events(empresa_id, user_id, kind, before_state, after_state,
    reason, actor_user_id)
  values (p_empresa_id, p_user_id, 'field_mode',
    jsonb_build_object('workMode', v_profile.work_mode),
    jsonb_build_object('workMode', v_next),
    nullif(btrim(left(coalesce(p_reason, ''), 500)), ''), v_uid);
  return jsonb_build_object('status', 'updated', 'userId', p_user_id,
    'workMode', v_next, 'fieldEnabled', v_next = 'field');
end;
$fn$;
revoke all on function public.eva_user_field_mode_set(uuid, uuid, boolean, text) from public, anon;
grant execute on function public.eva_user_field_mode_set(uuid, uuid, boolean, text) to authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava o vínculo e o histórico em private; mesma guarda de escrita.
create or replace function public.eva_user_employment_set(
  p_empresa_id uuid, p_user_id uuid, p_employment_type text, p_started_at date,
  p_cnpj text default null, p_reason text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid;
  v_type text := upper(btrim(coalesce(p_employment_type, '')));
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '[^0-9]', '', 'g'), '');
  v_before private.eva_user_employment_links;
  v_after jsonb;
begin
  v_uid := private.eva_user_work_assert_write(p_empresa_id, p_user_id);
  -- Serializa gravações do mesmo usuário (o primeiro vínculo ainda não tem linha para travar).
  perform pg_advisory_xact_lock(hashtextextended('eva_user_work:' || p_empresa_id::text || ':' || p_user_id::text, 0));
  if v_type not in ('CLT', 'PJ', 'MEI') then
    raise exception 'Vínculo inválido: use CLT, PJ ou MEI.' using errcode = '22023', hint = 'invalid_type';
  end if;
  if p_started_at is null or p_started_at < date '1990-01-01'
     or p_started_at > (now() at time zone 'America/Sao_Paulo')::date + 366 then
    raise exception 'Informe a data de início do vínculo.' using errcode = '22023', hint = 'invalid_start';
  end if;
  if v_type = 'CLT' then
    v_cnpj := null;
  elsif v_cnpj is not null and (v_cnpj !~ '^[0-9]{14}$' or v_cnpj ~ '^(.)\1{13}$') then
    raise exception 'CNPJ inválido.' using errcode = '22023', hint = 'invalid_cnpj';
  end if;
  select * into v_before from private.eva_user_employment_links
   where empresa_id = p_empresa_id and user_id = p_user_id
   for update;
  v_after := jsonb_build_object('type', v_type, 'startedAt', p_started_at, 'cnpj', v_cnpj);
  if v_before.user_id is not null and v_before.employment_type = v_type and v_before.started_at = p_started_at
     and v_before.cnpj_digits is not distinct from v_cnpj then
    return jsonb_build_object('status', 'unchanged', 'userId', p_user_id, 'employment', v_after);
  end if;
  insert into private.eva_user_employment_links(empresa_id, user_id, employment_type, started_at,
    cnpj_digits, updated_by, updated_at)
  values (p_empresa_id, p_user_id, v_type, p_started_at, v_cnpj, v_uid, now())
  on conflict (empresa_id, user_id) do update
    set employment_type = excluded.employment_type,
        started_at = excluded.started_at,
        cnpj_digits = excluded.cnpj_digits,
        updated_by = excluded.updated_by,
        updated_at = excluded.updated_at;
  insert into private.eva_user_work_link_events(empresa_id, user_id, kind, before_state, after_state,
    reason, actor_user_id)
  values (p_empresa_id, p_user_id, 'employment',
    case when v_before.user_id is null then null else jsonb_build_object(
      'type', v_before.employment_type, 'startedAt', v_before.started_at, 'cnpj', v_before.cnpj_digits) end,
    v_after, nullif(btrim(left(coalesce(p_reason, ''), 500)), ''), v_uid);
  return jsonb_build_object('status', 'updated', 'userId', p_user_id, 'employment', v_after);
end;
$fn$;
revoke all on function public.eva_user_employment_set(uuid, uuid, text, date, text, text) from public, anon;
grant execute on function public.eva_user_employment_set(uuid, uuid, text, date, text, text)
  to authenticated, service_role;

commit;
