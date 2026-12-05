-- EVA Academy unification — REVIEW-ONLY database candidate
--
-- This file is deliberately NOT in supabase/migrations. Materialize it with
-- `supabase migration new eva_academy_unification` only after all release
-- gates are green. It does not create auth.users, alter identities, activate
-- a queue/campaign/provider, or write finance/commission data.
--
-- Required gates before any production execution:
--  1. verified immutable encrypted source backup;
--  2. source manifest has exact counts + canonical SHA-256 checksums;
--  3. no unresolved/ambiguous central_user_id links;
--  4. release gates for queue, campaign, provider, finance and commission OFF.

create schema if not exists private;

-- Stable, machine-verifiable contract shared with the offline importer. Keep
-- ordering fixed: it is part of the foundation fingerprint.
create or replace function private.eva_academy_foundation_source_entities()
returns text[] language sql immutable security definer
set search_path = pg_catalog, private as $$
  select array[
    'academy_settings','admin_audit_logs','ai_generation_logs','compliance_events',
    'conversation_reviews','crm_records','game_achievements','game_analytics_events',
    'game_missions','game_practice_attempts','game_profiles','game_session_events',
    'game_sessions','lead_access_logs','leads','lessons','product_prices','profiles',
    'quiz_attempts','quiz_questions','quizzes','rate_limit_buckets','schema_migrations',
    'seller_game_achievements','seller_game_mission_progress','seller_lesson_progress',
    'seller_module_progress','seller_score_events','seller_training_plans','sellers',
    'simulation_evaluations','simulation_sessions','simulations','training_modules'
  ]::text[];
$$;

create or replace function private.eva_academy_import_manifest_values_valid(
  p_counts jsonb,
  p_checksums jsonb
) returns boolean language sql immutable security definer
set search_path = pg_catalog, private as $$
  select jsonb_typeof(p_counts)='object'
     and jsonb_typeof(p_checksums)='object'
     and not exists(select 1 from jsonb_each_text(p_counts) item where item.value !~ '^[0-9]+$')
     and not exists(select 1 from jsonb_each_text(p_checksums) item where item.value !~ '^[0-9a-f]{64}$');
$$;

create or replace function private.eva_academy_foundation_contract()
returns jsonb language sql immutable security definer
set search_path = pg_catalog, private as $$
  select jsonb_build_object(
    'version','2.0.0',
    'fingerprint','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',
    'sourceEntities',to_jsonb(private.eva_academy_foundation_source_entities()),
    'checksum',jsonb_build_object(
      'version','sha256-canonical-hash-lf-v1',
      'rowInput','canonical_hash',
      'order','legacy_row_id ASC',
      'delimiter','LF',
      'trailingDelimiter',false,
      'emptySha256','e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    )
  );
$$;

-- Academy is fail-closed until an audited company override activates it.
insert into private.eva_feature_flag_defaults(flag_key,enabled,config)
values('eva.academy',false,'{}'::jsonb)
on conflict(flag_key) do nothing;

-- The catalog and learner facts are stored outside the Data API surface. The
-- browser receives only guarded RPC projections below.
create table if not exists private.eva_academy_modules (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  legacy_source_id uuid not null,
  slug text not null,
  title text not null,
  description text,
  content jsonb not null default '{}'::jsonb,
  position integer not null default 0 check (position >= 0),
  published boolean not null default false,
  source_payload jsonb not null default '{}'::jsonb,
  imported_batch_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, legacy_source_id),
  unique (empresa_id, slug)
);

create table if not exists private.eva_academy_lessons (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  module_id uuid not null references private.eva_academy_modules(id) on delete restrict,
  legacy_source_id uuid not null,
  title text not null,
  position integer not null default 0 check (position >= 0),
  published boolean not null default false,
  content jsonb not null default '{}'::jsonb,
  source_payload jsonb not null default '{}'::jsonb,
  imported_batch_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, legacy_source_id)
);

-- profile_user_id is the existing local operational identity. It is resolved
-- from auth.uid()/central_user_id; it is never invented by an import.
create table if not exists private.eva_academy_module_progress (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  profile_user_id uuid not null references public.profiles(id) on delete restrict,
  module_id uuid not null references private.eva_academy_modules(id) on delete restrict,
  completed boolean not null default false,
  completed_at timestamptz,
  source_payload jsonb not null default '{}'::jsonb,
  imported_batch_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, profile_user_id, module_id),
  check ((not completed) or completed_at is not null)
);

create table if not exists private.eva_academy_lesson_progress (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  profile_user_id uuid not null references public.profiles(id) on delete restrict,
  lesson_id uuid not null references private.eva_academy_lessons(id) on delete restrict,
  completed boolean not null default false,
  completed_at timestamptz,
  source_payload jsonb not null default '{}'::jsonb,
  imported_batch_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, profile_user_id, lesson_id),
  check ((not completed) or completed_at is not null)
);

-- A batch is registered before staging rows arrive. The backup and expected
-- per-entity checksums are compulsory, so import fails closed.
create table if not exists private.eva_academy_import_batches (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  source_name text not null check (source_name = 'legacy_yatta_academy'),
  foundation_version text not null check (foundation_version='2.0.0'),
  foundation_fingerprint text not null check (foundation_fingerprint='c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2'),
  source_snapshot_sha256 text not null check (source_snapshot_sha256 ~ '^[0-9a-f]{64}$'),
  -- A non-secret WORM object reference accompanied by a mandatory 64-char
  -- content hash. The identifier itself is not emitted to CI logs.
  immutable_backup_ref text not null check (length(trim(immutable_backup_ref)) > 8),
  immutable_backup_sha256 text not null check (immutable_backup_sha256 ~ '^[0-9a-f]{64}$'),
  expected_counts jsonb not null,
  expected_checksums jsonb not null,
  status text not null default 'staging' check (status in ('staging','verified','committed','rejected')),
  verified_at timestamptz,
  committed_at timestamptz,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique (empresa_id, source_name, source_snapshot_sha256),
  check (private.eva_academy_import_manifest_values_valid(expected_counts,expected_checksums))
);

-- Staging is service-role-only. canonical_hash must be generated by the
-- read-only exporter from stable JSON (no credentials/PII in reports).
create table if not exists private.eva_academy_import_stage_rows (
  batch_id uuid not null references private.eva_academy_import_batches(id) on delete restrict,
  source_entity text not null check (source_entity=any(private.eva_academy_foundation_source_entities())),
  legacy_row_id uuid not null,
  subject_central_user_id uuid,
  payload jsonb not null,
  canonical_hash text not null check (canonical_hash ~ '^[0-9a-f]{64}$'),
  staged_at timestamptz not null default now(),
  primary key (batch_id, source_entity, legacy_row_id)
);

-- Append-only evidence: a legacy central identity is linked only to a
-- pre-existing profile. No email/CPF/password/auth.users field exists here.
create table if not exists private.eva_academy_identity_link_ledger (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references private.eva_academy_import_batches(id) on delete restrict,
  legacy_central_user_id uuid not null,
  profile_user_id uuid not null references public.profiles(id) on delete restrict,
  match_method text not null check (match_method = 'exact_central_user_id'),
  source_profile_legacy_id uuid,
  created_at timestamptz not null default now(),
  unique (batch_id, legacy_central_user_id),
  unique (batch_id, profile_user_id)
);

create index if not exists eva_academy_module_progress_scope_idx
  on private.eva_academy_module_progress (empresa_id, profile_user_id, completed);
create index if not exists eva_academy_lesson_progress_scope_idx
  on private.eva_academy_lesson_progress (empresa_id, profile_user_id, completed);
create index if not exists eva_academy_stage_rows_batch_entity_idx
  on private.eva_academy_import_stage_rows (batch_id, source_entity);

alter table private.eva_academy_modules enable row level security;
alter table private.eva_academy_lessons enable row level security;
alter table private.eva_academy_module_progress enable row level security;
alter table private.eva_academy_lesson_progress enable row level security;
alter table private.eva_academy_import_batches enable row level security;
alter table private.eva_academy_import_stage_rows enable row level security;
alter table private.eva_academy_identity_link_ledger enable row level security;

-- Never use ALL TABLES IN SCHEMA here: this migration must not alter grants
-- for unrelated private EVA/ERP objects.
revoke all on table
  private.eva_academy_modules,
  private.eva_academy_lessons,
  private.eva_academy_module_progress,
  private.eva_academy_lesson_progress,
  private.eva_academy_import_batches,
  private.eva_academy_import_stage_rows,
  private.eva_academy_identity_link_ledger
from public, anon, authenticated;
grant select, insert, update, delete on table
  private.eva_academy_modules,
  private.eva_academy_lessons,
  private.eva_academy_module_progress,
  private.eva_academy_lesson_progress,
  private.eva_academy_import_batches,
  private.eva_academy_import_stage_rows,
  private.eva_academy_identity_link_ledger
to service_role;

create or replace function private.eva_academy_forbid_evidence_mutation()
returns trigger language plpgsql security invoker set search_path = pg_catalog, private as $$
begin
  raise exception 'Academy import evidence is append-only' using errcode = '55000';
end;
$$;

drop trigger if exists eva_academy_identity_link_ledger_immutable on private.eva_academy_identity_link_ledger;
create trigger eva_academy_identity_link_ledger_immutable
before update or delete on private.eva_academy_identity_link_ledger
for each row execute function private.eva_academy_forbid_evidence_mutation();

drop trigger if exists eva_academy_import_stage_rows_immutable on private.eva_academy_import_stage_rows;
create trigger eva_academy_import_stage_rows_immutable
before update or delete on private.eva_academy_import_stage_rows
for each row execute function private.eva_academy_forbid_evidence_mutation();

-- All access starts with existing identity resolution and an active company
-- membership. C-Level is deliberately membership-scoped, never global.
create or replace function private.eva_academy_current_profile_id()
returns uuid language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_resolve_profile_user_id((select auth.uid()));
$$;

create or replace function private.eva_academy_active_company_member(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select p_profile_user_id is not null and exists (
    select 1 from public.crm_empresa_members membership
    join public.crm_empresas empresa on empresa.id = membership.empresa_id and empresa.active
    join public.profiles profile on profile.id = membership.user_id and profile.active
    where membership.empresa_id = p_empresa_id
      and membership.user_id = p_profile_user_id and membership.active
  );
$$;

create or replace function private.eva_academy_can_view_team(p_empresa_id uuid, p_profile_user_id uuid, p_team_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_academy_active_company_member(p_empresa_id, p_profile_user_id)
     and exists (
       select 1 from public.commercial_teams team
       where team.id = p_team_id and team.empresa_id = p_empresa_id and team.active
         and (team.supervisor_user_id = p_profile_user_id or exists (
           select 1 from public.crm_empresa_members m
           where m.empresa_id=p_empresa_id and m.user_id=p_profile_user_id and m.active and m.role='admin'
         ))
     );
$$;

create or replace function private.eva_academy_can_view_company(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_academy_active_company_member(p_empresa_id, p_profile_user_id)
     and exists (select 1 from public.user_roles r
                 where r.user_id=p_profile_user_id and r.role::text in ('master','admin','c_level'));
$$;

create or replace function private.eva_academy_feature_enabled(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select p_profile_user_id = private.eva_resolve_profile_user_id((select auth.uid())) and case
    when not coalesce(override.enabled,defaults.enabled,false) then false
    when override.empresa_id is null then coalesce(defaults.enabled,false)
    when jsonb_array_length(coalesce(override.config->'allowed_user_ids','[]'::jsonb))=0
     and jsonb_array_length(coalesce(override.config->'allowed_position_keys','[]'::jsonb))=0
     and jsonb_array_length(coalesce(override.config->'allowed_business_unit_ids','[]'::jsonb))=0 then true
    when (override.config->'allowed_user_ids') ? (select auth.uid())::text then true
    when exists(select 1 from private.eva_org_positions position where position.empresa_id=p_empresa_id and position.user_id=(select auth.uid()) and position.active and position.active_from<=current_date and (position.active_until is null or position.active_until>=current_date) and (override.config->'allowed_position_keys') ? position.position_key) then true
    else false end
  from private.eva_feature_flag_defaults defaults
  left join private.eva_feature_flag_overrides override on override.flag_key=defaults.flag_key and override.empresa_id=p_empresa_id
  where defaults.flag_key='eva.academy';
$$;

create or replace function private.eva_academy_learner_enabled(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_academy_active_company_member(p_empresa_id,p_profile_user_id)
     and exists(select 1 from public.user_roles role_row where role_row.user_id=p_profile_user_id and role_row.role::text='seller')
     and private.eva_has_capability(p_empresa_id,(select auth.uid()),'academy.learn')
     and private.eva_academy_feature_enabled(p_empresa_id,p_profile_user_id);
$$;

create or replace function private.eva_academy_team_reader_enabled(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_academy_active_company_member(p_empresa_id,p_profile_user_id)
     and private.eva_has_capability(p_empresa_id,(select auth.uid()),'academy.team.read')
     and private.eva_academy_feature_enabled(p_empresa_id,p_profile_user_id);
$$;

create or replace function private.eva_academy_company_reader_enabled(p_empresa_id uuid, p_profile_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select private.eva_academy_can_view_company(p_empresa_id,p_profile_user_id)
     and private.eva_has_capability(p_empresa_id,(select auth.uid()),'academy.company.read')
     and private.eva_academy_feature_enabled(p_empresa_id,p_profile_user_id);
$$;

-- No direct browser table grant. These three functions are the UI contract.
create or replace function public.eva_academy_my_progress(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id(); v_result jsonb;
begin
  if not private.eva_academy_learner_enabled(p_empresa_id, v_profile) then
    raise exception 'Academy learner scope denied' using errcode='42501';
  end if;
  with module_rows as (
    select m.id, m.slug, m.title, m.position, coalesce(mp.completed,false) completed,
      mp.completed_at, count(l.id)::int lessons_total,
      count(l.id) filter(where lp.completed)::int lessons_completed
    from private.eva_academy_modules m
    left join private.eva_academy_module_progress mp
      on mp.module_id=m.id and mp.profile_user_id=v_profile and mp.empresa_id=p_empresa_id
    left join private.eva_academy_lessons l
      on l.module_id=m.id and l.empresa_id=p_empresa_id and l.published
    left join private.eva_academy_lesson_progress lp
      on lp.lesson_id=l.id and lp.profile_user_id=v_profile and lp.empresa_id=p_empresa_id
    where m.empresa_id=p_empresa_id and m.published
    group by m.id,m.slug,m.title,m.position,mp.completed,mp.completed_at
  ), totals as (
    select count(*)::int modules_total, count(*) filter(where completed)::int modules_completed,
      coalesce(sum(lessons_total),0)::int lessons_total,
      coalesce(sum(lessons_completed),0)::int lessons_completed
    from module_rows
  )
  select jsonb_build_object(
    'empresaId',p_empresa_id,'learner',jsonb_build_object('userId',v_profile),
    'totals',jsonb_build_object('modulesTotal',t.modules_total,'modulesCompleted',t.modules_completed,'lessonsTotal',t.lessons_total,'lessonsCompleted',t.lessons_completed,'completionPct',case when t.lessons_total=0 then 0 else round(100.0*t.lessons_completed/t.lessons_total,2) end),
    'modules',coalesce((select jsonb_agg(jsonb_build_object('moduleId',r.id,'slug',r.slug,'title',r.title,'position',r.position,'completed',r.completed,'completedAt',r.completed_at,'lessonsTotal',r.lessons_total,'lessonsCompleted',r.lessons_completed,'completionPct',case when r.lessons_total=0 then 0 else round(100.0*r.lessons_completed/r.lessons_total,2) end) order by r.position,r.id) from module_rows r),'[]'::jsonb)
  ) into v_result from totals t;
  return coalesce(v_result,jsonb_build_object('empresaId',p_empresa_id,'learner',jsonb_build_object('userId',v_profile),'totals','{}'::jsonb,'modules','[]'::jsonb));
end;
$$;

create or replace function private.eva_academy_progress_rollup(p_empresa_id uuid, p_team_ids uuid[] default null)
returns jsonb language sql stable security definer
set search_path = pg_catalog, public, private as $$
  with scoped as (
    select distinct tm.seller_user_id profile_user_id, tm.team_id, t.name team_name
    from public.commercial_team_members tm join public.commercial_teams t on t.id=tm.team_id
    join public.profiles profile on profile.id=tm.seller_user_id and profile.active
    join public.crm_empresa_members membership on membership.empresa_id=p_empresa_id and membership.user_id=tm.seller_user_id and membership.active
    where t.empresa_id=p_empresa_id and t.active and tm.active
      and (p_team_ids is null or tm.team_id=any(p_team_ids))
  ), learner as (
    select s.team_id,s.team_name,s.profile_user_id,
      count(distinct m.id)::int modules_total,
      count(distinct m.id) filter(where mp.completed)::int modules_completed,
      count(distinct l.id)::int lessons_total,
      count(distinct l.id) filter(where lp.completed)::int lessons_completed,
      max(greatest(coalesce(mp.updated_at,'epoch'::timestamptz),coalesce(lp.updated_at,'epoch'::timestamptz))) filter(where mp.id is not null or lp.id is not null) last_activity_at
    from scoped s cross join private.eva_academy_modules m
    left join private.eva_academy_module_progress mp on mp.module_id=m.id and mp.profile_user_id=s.profile_user_id and mp.empresa_id=p_empresa_id
    left join private.eva_academy_lessons l on l.module_id=m.id and l.empresa_id=p_empresa_id and l.published
    left join private.eva_academy_lesson_progress lp on lp.lesson_id=l.id and lp.profile_user_id=s.profile_user_id and lp.empresa_id=p_empresa_id
    where m.empresa_id=p_empresa_id and m.published
    group by s.team_id,s.team_name,s.profile_user_id
  ), teams as (
    select team_id, max(team_name) team_name,
      jsonb_build_object('learnersTotal',count(*),'modulesTotal',coalesce(sum(modules_total),0),'modulesCompleted',coalesce(sum(modules_completed),0),'lessonsTotal',coalesce(sum(lessons_total),0),'lessonsCompleted',coalesce(sum(lessons_completed),0),'completionPct',case when coalesce(sum(lessons_total),0)=0 then 0 else round(100.0*sum(lessons_completed)/sum(lessons_total),2) end) totals,
      jsonb_agg(jsonb_build_object('userId',profile_user_id,'modulesTotal',modules_total,'modulesCompleted',modules_completed,'lessonsTotal',lessons_total,'lessonsCompleted',lessons_completed,'completionPct',case when lessons_total=0 then 0 else round(100.0*lessons_completed/lessons_total,2) end,'lastActivityAt',last_activity_at) order by profile_user_id) learners
    from learner group by team_id
  )
  select jsonb_build_object('totals',jsonb_build_object('learnersTotal',coalesce(sum((totals->>'learnersTotal')::int),0),'modulesTotal',coalesce(sum((totals->>'modulesTotal')::int),0),'modulesCompleted',coalesce(sum((totals->>'modulesCompleted')::int),0),'lessonsTotal',coalesce(sum((totals->>'lessonsTotal')::int),0),'lessonsCompleted',coalesce(sum((totals->>'lessonsCompleted')::int),0),'completionPct',case when coalesce(sum((totals->>'lessonsTotal')::int),0)=0 then 0 else round(100.0*sum((totals->>'lessonsCompleted')::int)/sum((totals->>'lessonsTotal')::int),2) end),'teams',coalesce(jsonb_agg(jsonb_build_object('teamId',team_id,'name',team_name,'totals',totals,'learners',learners) order by team_name),'[]'::jsonb)) from teams;
$$;

create or replace function public.eva_academy_team_progress(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id(); v_teams uuid[]; v_result jsonb;
begin
  if not private.eva_academy_team_reader_enabled(p_empresa_id,v_profile) then raise exception 'Academy team scope denied' using errcode='42501'; end if;
  select array_agg(t.id order by t.id) into v_teams from public.commercial_teams t where t.empresa_id=p_empresa_id and t.active and private.eva_academy_can_view_team(p_empresa_id,v_profile,t.id);
  if coalesce(cardinality(v_teams),0)=0 then raise exception 'Academy team scope denied' using errcode='42501'; end if;
  select jsonb_build_object('empresaId',p_empresa_id) || private.eva_academy_progress_rollup(p_empresa_id,v_teams) into v_result;
  return v_result;
end;
$$;

create or replace function public.eva_academy_company_progress(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id();
begin
  if not private.eva_academy_company_reader_enabled(p_empresa_id,v_profile) then raise exception 'Academy company scope denied' using errcode='42501'; end if;
  return jsonb_build_object('empresaId',p_empresa_id) || private.eva_academy_progress_rollup(p_empresa_id,null);
end;
$$;

-- Curriculum reads are narrowly projected; `source_payload` is historical
-- import evidence and is never returned through an authenticated RPC.
create or replace function public.eva_academy_module(p_empresa_id uuid, p_module_slug text)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id(); v_result jsonb;
begin
  if not private.eva_academy_learner_enabled(p_empresa_id,v_profile) then raise exception 'Academy learner scope denied' using errcode='42501'; end if;
  select jsonb_build_object(
    'module',jsonb_build_object('moduleId',m.id,'slug',m.slug,'title',m.title,'description',m.description,'content',m.content,'position',m.position),
    'lessons',coalesce(jsonb_agg(jsonb_build_object('lessonId',l.id,'title',l.title,'position',l.position,'completed',coalesce(lp.completed,false),'completedAt',lp.completed_at) order by l.position,l.id) filter (where l.id is not null),'[]'::jsonb)
  ) into v_result
  from private.eva_academy_modules m
  left join private.eva_academy_lessons l on l.module_id=m.id and l.empresa_id=p_empresa_id and l.published
  left join private.eva_academy_lesson_progress lp on lp.lesson_id=l.id and lp.empresa_id=p_empresa_id and lp.profile_user_id=v_profile
  where m.empresa_id=p_empresa_id and m.slug=p_module_slug and m.published
  group by m.id,m.slug,m.title,m.description,m.content,m.position;
  if v_result is null then raise exception 'Academy module not found' using errcode='P0002'; end if;
  return v_result;
end;
$$;

create or replace function public.eva_academy_lesson(p_empresa_id uuid, p_lesson_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id(); v_result jsonb;
begin
  if not private.eva_academy_learner_enabled(p_empresa_id,v_profile) then raise exception 'Academy learner scope denied' using errcode='42501'; end if;
  select jsonb_build_object(
    'module',jsonb_build_object('moduleId',m.id,'slug',m.slug,'title',m.title),
    'lesson',jsonb_build_object('lessonId',l.id,'title',l.title,'position',l.position,'content',l.content,'completed',coalesce(lp.completed,false),'completedAt',lp.completed_at)
  ) into v_result
  from private.eva_academy_lessons l join private.eva_academy_modules m on m.id=l.module_id
  left join private.eva_academy_lesson_progress lp on lp.lesson_id=l.id and lp.empresa_id=p_empresa_id and lp.profile_user_id=v_profile
  where l.id=p_lesson_id and l.empresa_id=p_empresa_id and l.published and m.published;
  if v_result is null then raise exception 'Academy lesson not found' using errcode='P0002'; end if;
  return v_result;
end;
$$;

-- A learner can complete only a published lesson in their own active company.
-- Replays are idempotent and never accept a user id or arbitrary progress.
create or replace function public.eva_academy_complete_lesson(p_empresa_id uuid, p_lesson_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_profile uuid := private.eva_academy_current_profile_id(); v_module uuid; v_all_complete boolean;
begin
  if not private.eva_academy_learner_enabled(p_empresa_id,v_profile) then raise exception 'Academy learner scope denied' using errcode='42501'; end if;
  select l.module_id into v_module from private.eva_academy_lessons l join private.eva_academy_modules m on m.id=l.module_id
  where l.id=p_lesson_id and l.empresa_id=p_empresa_id and l.published and m.published;
  if v_module is null then raise exception 'Academy lesson not found' using errcode='P0002'; end if;
  insert into private.eva_academy_lesson_progress(empresa_id,profile_user_id,lesson_id,completed,completed_at,source_payload)
  values(p_empresa_id,v_profile,p_lesson_id,true,now(),'{}'::jsonb)
  on conflict(empresa_id,profile_user_id,lesson_id) do update set completed=true,completed_at=coalesce(private.eva_academy_lesson_progress.completed_at,excluded.completed_at),updated_at=now();
  select exists(select 1 from private.eva_academy_lessons l where l.module_id=v_module and l.empresa_id=p_empresa_id and l.published)
     and not exists(select 1 from private.eva_academy_lessons l left join private.eva_academy_lesson_progress lp on lp.lesson_id=l.id and lp.empresa_id=p_empresa_id and lp.profile_user_id=v_profile where l.module_id=v_module and l.empresa_id=p_empresa_id and l.published and not coalesce(lp.completed,false)) into v_all_complete;
  insert into private.eva_academy_module_progress(empresa_id,profile_user_id,module_id,completed,completed_at,source_payload)
  values(p_empresa_id,v_profile,v_module,v_all_complete,case when v_all_complete then now() else null end,'{}'::jsonb)
  on conflict(empresa_id,profile_user_id,module_id) do update set completed=private.eva_academy_module_progress.completed or excluded.completed,completed_at=coalesce(private.eva_academy_module_progress.completed_at,excluded.completed_at),updated_at=now();
  return public.eva_academy_my_progress(p_empresa_id);
end;
$$;

-- Verify runs before hydration. It has no side effects beyond status metadata;
-- a failed verification can never make catalog/progress visible.
create or replace function private.eva_academy_verify_import_batch(p_batch_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private, extensions as $$
declare b private.eva_academy_import_batches%rowtype; mismatches jsonb; unresolved bigint; duplicate_profiles bigint; missing_profiles bigint; calculated jsonb;
begin
  select * into b from private.eva_academy_import_batches where id=p_batch_id for update;
  if not found then raise exception 'Unknown Academy import batch' using errcode='22023'; end if;
  if b.status not in ('staging','rejected') then raise exception 'Academy import batch is not stageable' using errcode='55000'; end if;
  select jsonb_object_agg(source_entity,jsonb_build_object('count',row_count,'checksum',checksum) order by source_entity) into calculated from (
    select entity.source_entity,
      count(staged.legacy_row_id)::int row_count,
      encode(extensions.digest(coalesce(string_agg(staged.canonical_hash,E'\n' order by staged.legacy_row_id),''),'sha256'),'hex') checksum
    from unnest(private.eva_academy_foundation_source_entities()) entity(source_entity)
    left join private.eva_academy_import_stage_rows staged
      on staged.batch_id=p_batch_id and staged.source_entity=entity.source_entity
    group by entity.source_entity
  ) x;
  -- Full 34/34 manifest parity is bidirectional. `calculated` materializes
  -- zero-row entities with SHA-256(empty), while missing/extra manifest keys,
  -- count drift, or checksum drift reject the whole batch.
  select coalesce(jsonb_agg(jsonb_build_object(
    'entity',manifest.key,
    'expected',jsonb_build_object('count',b.expected_counts->manifest.key,'checksum',b.expected_checksums->manifest.key),
    'actual',calculated->manifest.key
  ) order by manifest.key),'[]'::jsonb) into mismatches
  from (
    select counts.key from jsonb_object_keys(b.expected_counts) as counts(key)
    union select checksums.key from jsonb_object_keys(b.expected_checksums) as checksums(key)
    union select actual.key from jsonb_object_keys(calculated) as actual(key)
  ) manifest
  where b.expected_counts->manifest.key is null
     or b.expected_checksums->manifest.key is null
     or calculated->manifest.key is null
     or coalesce((calculated->manifest.key->>'count')::int,-1) <> (b.expected_counts->>manifest.key)::int
     or coalesce(calculated->manifest.key->>'checksum','') <> b.expected_checksums->>manifest.key;
  -- The canonical exporter MUST put profiles.central_user_id in
  -- subject_central_user_id for each source_entity='profiles' row. This
  -- explicitly detects missing/duplicate historical profile links before any
  -- target row becomes visible.
  select count(*) into missing_profiles from private.eva_academy_import_stage_rows where batch_id=p_batch_id and source_entity='profiles' and subject_central_user_id is null;
  select count(*) into duplicate_profiles from (select subject_central_user_id from private.eva_academy_import_stage_rows where batch_id=p_batch_id and source_entity='profiles' and subject_central_user_id is not null group by subject_central_user_id having count(*)>1) duplicated;
  select count(*) into unresolved from (select distinct subject_central_user_id from private.eva_academy_import_stage_rows where batch_id=p_batch_id and subject_central_user_id is not null) s left join public.profiles p on p.central_user_id=s.subject_central_user_id where p.id is null;
  if jsonb_array_length(mismatches)>0 or unresolved<>0 or missing_profiles<>0 or duplicate_profiles<>0 then
    update private.eva_academy_import_batches set status='rejected' where id=p_batch_id;
    return jsonb_build_object('verified',false,'mismatches',mismatches,'unresolvedIdentityLinks',unresolved,'missingSourceProfileLinks',missing_profiles,'duplicateSourceProfileLinks',duplicate_profiles);
  end if;
  insert into private.eva_academy_identity_link_ledger(batch_id,legacy_central_user_id,profile_user_id,match_method,source_profile_legacy_id)
  select p_batch_id, staged.subject_central_user_id, profile.id, 'exact_central_user_id', staged.legacy_row_id
  from private.eva_academy_import_stage_rows staged
  join public.profiles profile on profile.central_user_id=staged.subject_central_user_id
  where staged.batch_id=p_batch_id and staged.source_entity='profiles';
  update private.eva_academy_import_batches set status='verified',verified_at=now() where id=p_batch_id;
  return jsonb_build_object('verified',true,'mismatches','[]'::jsonb,'unresolvedIdentityLinks',0,'missingSourceProfileLinks',0,'duplicateSourceProfileLinks',0);
end;
$$;

revoke all on function private.eva_academy_foundation_source_entities() from public, anon, authenticated;
revoke all on function private.eva_academy_import_manifest_values_valid(jsonb,jsonb) from public, anon, authenticated;
revoke all on function private.eva_academy_foundation_contract() from public, anon, authenticated;
grant execute on function private.eva_academy_foundation_source_entities() to service_role;
grant execute on function private.eva_academy_import_manifest_values_valid(jsonb,jsonb) to service_role;
grant execute on function private.eva_academy_foundation_contract() to service_role;
revoke all on function private.eva_academy_forbid_evidence_mutation() from public, anon, authenticated;
revoke all on function private.eva_academy_current_profile_id() from public, anon, authenticated;
revoke all on function private.eva_academy_active_company_member(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_can_view_team(uuid,uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_can_view_company(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_feature_enabled(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_learner_enabled(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_team_reader_enabled(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_company_reader_enabled(uuid,uuid) from public, anon, authenticated;
revoke all on function private.eva_academy_progress_rollup(uuid,uuid[]) from public, anon, authenticated;
revoke all on function private.eva_academy_verify_import_batch(uuid) from public, anon, authenticated;
revoke all on function public.eva_academy_my_progress(uuid) from public, anon;
revoke all on function public.eva_academy_team_progress(uuid) from public, anon;
revoke all on function public.eva_academy_company_progress(uuid) from public, anon;
revoke all on function public.eva_academy_module(uuid,text) from public, anon;
revoke all on function public.eva_academy_lesson(uuid,uuid) from public, anon;
revoke all on function public.eva_academy_complete_lesson(uuid,uuid) from public, anon;
grant execute on function public.eva_academy_my_progress(uuid) to authenticated;
grant execute on function public.eva_academy_team_progress(uuid) to authenticated;
grant execute on function public.eva_academy_company_progress(uuid) to authenticated;
grant execute on function public.eva_academy_module(uuid,text) to authenticated;
grant execute on function public.eva_academy_lesson(uuid,uuid) to authenticated;
grant execute on function public.eva_academy_complete_lesson(uuid,uuid) to authenticated;
grant execute on function private.eva_academy_verify_import_batch(uuid) to service_role;
