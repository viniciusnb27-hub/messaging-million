begin;

-- Yatta Academy: schema `academy` (treinamento comercial, score e liberacao de leads).
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23
-- because the cutover SQL was applied from another machine and never committed
-- (supabase_migrations.schema_migrations has this version with empty statements).
-- Production already has this version recorded, so this file is never re-applied
-- in production; it exists so the repository and fresh databases (CI/db-local)
-- match production.
--
-- Scope of this file: role academy_app, schema, 37 tables, constraints, indexes,
-- RLS + 39 policies, academy.set_updated_at() and its 18 updated_at triggers,
-- grants (no anon/authenticated access: the schema is not exposed in PostgREST)
-- and the game_achievements catalog rows.

-- Dedicated login role for the Academy app (Next.js). Its password is set by IT
-- outside the repository; a fresh database gets the role without a password.
do $$
begin
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'academy_app') then
    create role academy_app login noinherit;
  end if;
end;
$$;
alter role academy_app set search_path = academy, pg_catalog;
alter role academy_app set statement_timeout = '20s';
alter role academy_app set idle_in_transaction_session_timeout = '30s';
alter role academy_app set lock_timeout = '5s';
comment on role academy_app is 'Yatta Academy (Next.js) - acesso somente ao schema academy. LOGIN/PASSWORD definidos pela TI fora do repositorio.';

create schema if not exists academy;
comment on schema academy is 'Yatta Academy: treinamento comercial com IA, score e liberacao de leads. Nao exposto no PostgREST.';
revoke all on schema academy from public;
revoke all on schema academy from anon, authenticated;
grant usage on schema academy to academy_app, service_role;

-- Tables ------------------------------------------------------------------

create table if not exists academy.academy_settings (
  key text not null,
  value_json jsonb default '{}'::jsonb not null,
  updated_at timestamp with time zone default now() not null,
  constraint academy_settings_pkey PRIMARY KEY (key)
);

create table if not exists academy.admin_audit_logs (
  id uuid default gen_random_uuid() not null,
  actor_central_user_id text not null,
  target_seller_id uuid,
  action text not null,
  reason text not null,
  metadata jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint admin_audit_logs_pkey PRIMARY KEY (id)
);

create table if not exists academy.ai_generation_logs (
  id uuid default gen_random_uuid() not null,
  seller_id uuid,
  session_id uuid,
  feature text not null,
  model text,
  status text not null,
  error_message text,
  metadata jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint ai_generation_logs_pkey PRIMARY KEY (id),
  constraint ai_generation_logs_status_check CHECK ((status = ANY (ARRAY['success'::text, 'error'::text, 'skipped'::text])))
);

create table if not exists academy.compliance_events (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  source_type text not null,
  source_id uuid,
  risk_phrase text not null,
  severity text not null,
  suggested_response text not null,
  resolved boolean default false not null,
  created_at timestamp with time zone default now() not null,
  constraint compliance_events_pkey PRIMARY KEY (id)
);

create table if not exists academy.conversation_reviews (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  lead_id uuid,
  conversation_text text not null,
  score_total integer not null,
  analysis_json jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint conversation_reviews_pkey PRIMARY KEY (id)
);

create table if not exists academy.crm_records (
  id uuid default gen_random_uuid() not null,
  lead_id uuid not null,
  seller_id uuid not null,
  lead_type text not null,
  lives_count integer not null,
  main_pain text not null,
  indicated_product text not null,
  main_objection text not null,
  presented_price text not null,
  next_step text not null,
  follow_up_date date not null,
  conversation_summary text not null,
  completed boolean default false not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint crm_records_pkey PRIMARY KEY (id)
);

create table if not exists academy.eva_lead_assignments (
  id uuid default gen_random_uuid() not null,
  empresa_id uuid not null,
  lead_id uuid not null,
  seller_user_id uuid not null,
  previous_seller_user_id uuid,
  actor_user_id uuid,
  assigned_at timestamp with time zone default now() not null,
  constraint eva_lead_assignments_pkey PRIMARY KEY (id)
);

create table if not exists academy.eva_lead_release_decisions (
  id uuid default gen_random_uuid() not null,
  empresa_id uuid not null,
  lead_id uuid,
  seller_user_id uuid not null,
  mode text not null,
  reason text not null,
  action text not null,
  actor_user_id uuid,
  created_at timestamp with time zone default now() not null,
  constraint eva_lead_release_decisions_pkey PRIMARY KEY (id),
  constraint eva_lead_release_decisions_action_check CHECK ((action = ANY (ARRAY['would_block'::text, 'rerouted_to_queue'::text, 'kept_previous_owner'::text])))
);

create table if not exists academy.eva_lead_release_exemptions (
  empresa_id uuid not null,
  seller_user_id uuid not null,
  reason text not null,
  granted_by uuid,
  granted_at timestamp with time zone default now() not null,
  valid_until timestamp with time zone,
  constraint eva_lead_release_exemptions_pkey PRIMARY KEY (empresa_id, seller_user_id)
);

create table if not exists academy.eva_lead_release_policies (
  empresa_id uuid not null,
  mode text default 'off'::text not null,
  min_level integer default 1 not null,
  min_score integer,
  require_approved boolean default false not null,
  require_enrollment boolean default true not null,
  gate_self_created boolean default false not null,
  timezone text default 'America/Sao_Paulo'::text not null,
  reason text,
  updated_by uuid,
  updated_at timestamp with time zone default now() not null,
  constraint eva_lead_release_policies_pkey PRIMARY KEY (empresa_id),
  constraint eva_lead_release_policies_min_level_check CHECK (((min_level >= 0) AND (min_level <= 5))),
  constraint eva_lead_release_policies_min_score_check CHECK (((min_score >= 0) AND (min_score <= 100))),
  constraint eva_lead_release_policies_mode_check CHECK ((mode = ANY (ARRAY['off'::text, 'shadow'::text, 'enforce'::text])))
);

create table if not exists academy.game_achievements (
  id text not null,
  title text not null,
  description text not null,
  created_at timestamp with time zone default now() not null,
  constraint game_achievements_pkey PRIMARY KEY (id)
);

create table if not exists academy.game_analytics_events (
  id uuid default gen_random_uuid() not null,
  seller_id uuid,
  session_id uuid,
  event_name text not null,
  metadata jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint game_analytics_events_pkey PRIMARY KEY (id)
);

create table if not exists academy.game_missions (
  id uuid default gen_random_uuid() not null,
  external_id text not null,
  company_id text default 'mobimedical'::text not null,
  title text not null,
  district text not null,
  description text not null,
  version integer default 1 not null,
  status text default 'published'::text not null,
  definition_json jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  content_hash text,
  published_at timestamp with time zone,
  created_by text,
  constraint game_missions_pkey PRIMARY KEY (id),
  constraint game_missions_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'archived'::text]))),
  constraint game_missions_version_check CHECK ((version > 0))
);

create table if not exists academy.game_practice_attempts (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  mode text not null,
  challenge_id text not null,
  choice_id text not null,
  correct boolean not null,
  score integer not null,
  competency text not null,
  xp_earned integer default 0 not null,
  created_at timestamp with time zone default now() not null,
  constraint game_practice_attempts_pkey PRIMARY KEY (id),
  constraint game_practice_attempts_mode_check CHECK ((mode = ANY (ARRAY['duty'::text, 'arena'::text, 'laboratory'::text]))),
  constraint game_practice_attempts_score_check CHECK (((score >= 0) AND (score <= 100))),
  constraint game_practice_attempts_xp_earned_check CHECK ((xp_earned >= 0))
);

create table if not exists academy.game_profiles (
  seller_id uuid not null,
  total_xp integer default 0 not null,
  preferred_mode text default 'guided'::text not null,
  quality_preference text default 'auto'::text not null,
  accessibility_preferences jsonb default '{}'::jsonb not null,
  leaderboard_opt_in boolean default false not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  avatar_config jsonb default '{"skinTone": "medium", "bodyShape": "balanced", "accentColor": "cyan", "uniformStyle": "clinical"}'::jsonb not null,
  constraint game_profiles_pkey PRIMARY KEY (seller_id),
  constraint game_profiles_preferred_mode_check CHECK ((preferred_mode = ANY (ARRAY['guided'::text, 'consultant'::text, 'essential'::text]))),
  constraint game_profiles_quality_preference_check CHECK ((quality_preference = ANY (ARRAY['auto'::text, 'high'::text, 'balanced'::text, 'economy'::text]))),
  constraint game_profiles_total_xp_check CHECK ((total_xp >= 0))
);

create table if not exists academy.game_session_events (
  id uuid default gen_random_uuid() not null,
  session_id uuid not null,
  action_type text not null,
  idempotency_key text not null,
  payload_json jsonb default '{}'::jsonb not null,
  result_json jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  sequence integer not null,
  constraint game_session_events_pkey PRIMARY KEY (id),
  constraint game_session_events_session_id_idempotency_key_key UNIQUE (session_id, idempotency_key)
);

create table if not exists academy.game_sessions (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  mission_id uuid not null,
  mode text default 'campaign'::text not null,
  status text default 'in_progress'::text not null,
  checkpoint_json jsonb default '{}'::jsonb not null,
  score_total integer,
  started_at timestamp with time zone default now() not null,
  finished_at timestamp with time zone,
  updated_at timestamp with time zone default now() not null,
  difficulty text default 'guided'::text not null,
  checkpoint_version integer default 1 not null,
  evaluation_json jsonb,
  xp_earned integer default 0 not null,
  last_activity_at timestamp with time zone default now() not null,
  constraint game_sessions_pkey PRIMARY KEY (id),
  constraint game_sessions_checkpoint_version_check CHECK ((checkpoint_version > 0)),
  constraint game_sessions_difficulty_check CHECK ((difficulty = ANY (ARRAY['guided'::text, 'consultant'::text]))),
  constraint game_sessions_mode_check CHECK ((mode = ANY (ARRAY['campaign'::text, 'duty'::text, 'arena'::text, 'laboratory'::text, 'league'::text]))),
  constraint game_sessions_score_total_check CHECK (((score_total >= 0) AND (score_total <= 100))),
  constraint game_sessions_status_check CHECK ((status = ANY (ARRAY['in_progress'::text, 'completed'::text, 'abandoned'::text]))),
  constraint game_sessions_xp_earned_check CHECK ((xp_earned >= 0))
);

create table if not exists academy.lead_access_logs (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  previous_level integer not null,
  new_level integer not null,
  reason text not null,
  daily_limit integer,
  created_at timestamp with time zone default now() not null,
  constraint lead_access_logs_pkey PRIMARY KEY (id)
);

create table if not exists academy.leads (
  id uuid default gen_random_uuid() not null,
  external_id text,
  name text not null,
  company text,
  type text not null,
  lives_count integer default 0 not null,
  pain text not null,
  source text not null,
  product_interest text not null,
  lead_score integer default 0 not null,
  urgency text default 'Media'::text not null,
  is_decision_maker boolean default false not null,
  status text default 'novo'::text not null,
  assigned_to uuid,
  assigned_at timestamp with time zone,
  next_step text default ''::text not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint leads_pkey PRIMARY KEY (id),
  constraint leads_external_id_key UNIQUE (external_id)
);

create table if not exists academy.lessons (
  id uuid default gen_random_uuid() not null,
  external_id text not null,
  module_id uuid not null,
  title text not null,
  content text not null,
  video_embed_url text,
  "order" integer not null,
  duration_minutes integer default 0 not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint lessons_pkey PRIMARY KEY (id),
  constraint lessons_module_id_external_id_key UNIQUE (module_id, external_id)
);

create table if not exists academy.product_prices (
  id text not null,
  category text not null,
  name text not null,
  price numeric not null,
  price_label text not null,
  notes text,
  min_lives integer,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint product_prices_pkey PRIMARY KEY (id)
);

create table if not exists academy.profiles (
  id uuid default gen_random_uuid() not null,
  central_user_id text,
  name text not null,
  email text not null,
  role text default 'seller'::text not null,
  central_status text default 'active'::text not null,
  avatar_url text,
  last_synced_at timestamp with time zone,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  user_id uuid,
  identity_link_method text,
  identity_linked_at timestamp with time zone,
  constraint profiles_pkey PRIMARY KEY (id),
  constraint profiles_central_user_id_key UNIQUE (central_user_id),
  constraint profiles_user_id_key UNIQUE (user_id),
  constraint profiles_identity_link_method_check CHECK ((identity_link_method = ANY (ARRAY['central_user_id'::text, 'email'::text, 'manual'::text, 'supabase_auth'::text]))),
  constraint profiles_role_check CHECK ((role = ANY (ARRAY['seller'::text, 'manager'::text, 'admin'::text, 'root_admin'::text])))
);

create table if not exists academy.quiz_attempts (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  quiz_id uuid not null,
  score integer not null,
  answers_json jsonb default '{}'::jsonb not null,
  passed boolean default false not null,
  compliance_failed boolean default false not null,
  created_at timestamp with time zone default now() not null,
  constraint quiz_attempts_pkey PRIMARY KEY (id)
);

create table if not exists academy.quiz_questions (
  id uuid default gen_random_uuid() not null,
  quiz_id uuid not null,
  external_id text not null,
  question text not null,
  options_json jsonb default '[]'::jsonb not null,
  correct_answer text not null,
  explanation text not null,
  category text not null,
  weight integer default 1 not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint quiz_questions_pkey PRIMARY KEY (id),
  constraint quiz_questions_quiz_id_external_id_key UNIQUE (quiz_id, external_id)
);

create table if not exists academy.quizzes (
  id uuid default gen_random_uuid() not null,
  module_id uuid,
  external_id text not null,
  title text not null,
  type text default 'diagnostic'::text not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint quizzes_pkey PRIMARY KEY (id),
  constraint quizzes_external_id_key UNIQUE (external_id)
);

create table if not exists academy.rate_limit_buckets (
  key text not null,
  count integer default 0 not null,
  reset_at timestamp with time zone not null,
  updated_at timestamp with time zone default now() not null,
  constraint rate_limit_buckets_pkey PRIMARY KEY (key)
);

create table if not exists academy.seller_game_achievements (
  seller_id uuid not null,
  achievement_id text not null,
  source_session_id uuid,
  earned_at timestamp with time zone default now() not null,
  constraint seller_game_achievements_pkey PRIMARY KEY (seller_id, achievement_id)
);

create table if not exists academy.seller_game_mission_progress (
  seller_id uuid not null,
  mission_id uuid not null,
  attempts integer default 0 not null,
  best_score integer default 0 not null,
  total_xp integer default 0 not null,
  competency_scores_json jsonb default '{}'::jsonb not null,
  completed_at timestamp with time zone,
  updated_at timestamp with time zone default now() not null,
  constraint seller_game_mission_progress_pkey PRIMARY KEY (seller_id, mission_id),
  constraint seller_game_mission_progress_best_score_check CHECK (((best_score >= 0) AND (best_score <= 100))),
  constraint seller_game_mission_progress_total_xp_check CHECK ((total_xp >= 0))
);

create table if not exists academy.seller_lesson_progress (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  lesson_id uuid not null,
  watched_at timestamp with time zone default now() not null,
  created_at timestamp with time zone default now() not null,
  constraint seller_lesson_progress_pkey PRIMARY KEY (id),
  constraint seller_lesson_progress_seller_id_lesson_id_key UNIQUE (seller_id, lesson_id)
);

create table if not exists academy.seller_module_progress (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  module_id uuid not null,
  status text default 'locked'::text not null,
  progress integer default 0 not null,
  score integer default 0 not null,
  completed_at timestamp with time zone,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint seller_module_progress_pkey PRIMARY KEY (id),
  constraint seller_module_progress_seller_id_module_id_key UNIQUE (seller_id, module_id),
  constraint seller_module_progress_status_check CHECK ((status = ANY (ARRAY['locked'::text, 'in_progress'::text, 'completed'::text, 'failed'::text])))
);

create table if not exists academy.seller_score_events (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  source_type text not null,
  source_id uuid,
  delta integer default 0 not null,
  score_after integer not null,
  reason text not null,
  created_at timestamp with time zone default now() not null,
  constraint seller_score_events_pkey PRIMARY KEY (id)
);

create table if not exists academy.seller_training_plans (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  title text not null,
  status text default 'active'::text not null,
  items_json jsonb default '[]'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint seller_training_plans_pkey PRIMARY KEY (id)
);

create table if not exists academy.sellers (
  id uuid default gen_random_uuid() not null,
  profile_id uuid not null,
  score_total numeric default 0 not null,
  current_level integer default 0 not null,
  compliance_status text default 'safe'::text not null,
  daily_lead_limit integer default 0 not null,
  leads_assigned_today integer default 0 not null,
  conversion_rate numeric default 0 not null,
  response_rate numeric default 0 not null,
  simulations_passed integer default 0 not null,
  spin_simulation_passed boolean default false not null,
  objection_simulation_passed boolean default false not null,
  crm_completion_rate numeric default 0 not null,
  compliance_violations integer default 0 not null,
  recurring_errors jsonb default '[]'::jsonb not null,
  certified_at timestamp with time zone,
  blocked_until timestamp with time zone,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  approved boolean default false not null,
  approved_at timestamp with time zone,
  approved_by text,
  approved_reason text,
  constraint sellers_pkey PRIMARY KEY (id),
  constraint sellers_profile_id_key UNIQUE (profile_id),
  constraint sellers_compliance_status_check CHECK ((compliance_status = ANY (ARRAY['safe'::text, 'attention'::text, 'failed'::text])))
);

create table if not exists academy.simulation_evaluations (
  id uuid default gen_random_uuid() not null,
  session_id uuid,
  seller_id uuid not null,
  score_total integer not null,
  scores_json jsonb default '{}'::jsonb not null,
  approved boolean default false not null,
  level_detected text not null,
  strengths_json jsonb default '[]'::jsonb not null,
  improvements_json jsonb default '[]'::jsonb not null,
  compliance_violations_json jsonb default '[]'::jsonb not null,
  next_action text not null,
  raw_ai_json jsonb default '{}'::jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint simulation_evaluations_pkey PRIMARY KEY (id)
);

create table if not exists academy.simulation_sessions (
  id uuid default gen_random_uuid() not null,
  seller_id uuid not null,
  simulation_id uuid not null,
  status text default 'started'::text not null,
  transcript_json jsonb default '[]'::jsonb not null,
  started_at timestamp with time zone default now() not null,
  finished_at timestamp with time zone,
  constraint simulation_sessions_pkey PRIMARY KEY (id)
);

create table if not exists academy.simulations (
  id uuid default gen_random_uuid() not null,
  external_id text not null,
  title text not null,
  persona text not null,
  context text not null,
  pain text not null,
  objections_json jsonb default '[]'::jsonb not null,
  transactional_state text not null,
  difficulty text not null,
  target_skills_json jsonb default '[]'::jsonb not null,
  opening_message text default ''::text not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint simulations_pkey PRIMARY KEY (id),
  constraint simulations_external_id_key UNIQUE (external_id)
);

create table if not exists academy.training_modules (
  id uuid default gen_random_uuid() not null,
  external_id text not null,
  title text not null,
  slug text not null,
  description text not null,
  objective text default ''::text not null,
  "order" integer not null,
  is_eliminatory boolean default false not null,
  required_score integer default 80 not null,
  cover_type text not null,
  cards_json jsonb default '[]'::jsonb not null,
  exercise text default ''::text not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint training_modules_pkey PRIMARY KEY (id),
  constraint training_modules_external_id_key UNIQUE (external_id),
  constraint training_modules_slug_key UNIQUE (slug)
);

-- Foreign keys (after all tables) -----------------------------------------

do $$
declare
  v_fk record;
begin
  for v_fk in
    select * from (values
      ('academy.admin_audit_logs', 'admin_audit_logs_target_seller_id_fkey', 'FOREIGN KEY (target_seller_id) REFERENCES academy.sellers(id) ON DELETE SET NULL'),
      ('academy.ai_generation_logs', 'ai_generation_logs_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE SET NULL'),
      ('academy.ai_generation_logs', 'ai_generation_logs_session_id_fkey', 'FOREIGN KEY (session_id) REFERENCES academy.simulation_sessions(id) ON DELETE SET NULL'),
      ('academy.compliance_events', 'compliance_events_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.conversation_reviews', 'conversation_reviews_lead_id_fkey', 'FOREIGN KEY (lead_id) REFERENCES academy.leads(id) ON DELETE SET NULL'),
      ('academy.conversation_reviews', 'conversation_reviews_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.crm_records', 'crm_records_lead_id_fkey', 'FOREIGN KEY (lead_id) REFERENCES academy.leads(id) ON DELETE CASCADE'),
      ('academy.crm_records', 'crm_records_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.eva_lead_release_exemptions', 'eva_lead_release_exemptions_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.crm_empresas(id) ON DELETE CASCADE'),
      ('academy.eva_lead_release_exemptions', 'eva_lead_release_exemptions_granted_by_fkey', 'FOREIGN KEY (granted_by) REFERENCES auth.users(id) ON DELETE SET NULL'),
      ('academy.eva_lead_release_exemptions', 'eva_lead_release_exemptions_seller_user_id_fkey', 'FOREIGN KEY (seller_user_id) REFERENCES auth.users(id) ON DELETE CASCADE'),
      ('academy.eva_lead_release_policies', 'eva_lead_release_policies_empresa_id_fkey', 'FOREIGN KEY (empresa_id) REFERENCES public.crm_empresas(id) ON DELETE CASCADE'),
      ('academy.eva_lead_release_policies', 'eva_lead_release_policies_updated_by_fkey', 'FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL'),
      ('academy.game_analytics_events', 'game_analytics_events_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE SET NULL'),
      ('academy.game_analytics_events', 'game_analytics_events_session_id_fkey', 'FOREIGN KEY (session_id) REFERENCES academy.game_sessions(id) ON DELETE CASCADE'),
      ('academy.game_practice_attempts', 'game_practice_attempts_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.game_profiles', 'game_profiles_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.game_session_events', 'game_session_events_session_id_fkey', 'FOREIGN KEY (session_id) REFERENCES academy.game_sessions(id) ON DELETE CASCADE'),
      ('academy.game_sessions', 'game_sessions_mission_id_fkey', 'FOREIGN KEY (mission_id) REFERENCES academy.game_missions(id) ON DELETE RESTRICT'),
      ('academy.game_sessions', 'game_sessions_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.lead_access_logs', 'lead_access_logs_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.leads', 'leads_assigned_to_fkey', 'FOREIGN KEY (assigned_to) REFERENCES academy.sellers(id) ON DELETE SET NULL'),
      ('academy.lessons', 'lessons_module_id_fkey', 'FOREIGN KEY (module_id) REFERENCES academy.training_modules(id) ON DELETE CASCADE'),
      ('academy.profiles', 'profiles_user_id_fkey', 'FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE SET NULL'),
      ('academy.quiz_attempts', 'quiz_attempts_quiz_id_fkey', 'FOREIGN KEY (quiz_id) REFERENCES academy.quizzes(id) ON DELETE CASCADE'),
      ('academy.quiz_attempts', 'quiz_attempts_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.quiz_questions', 'quiz_questions_quiz_id_fkey', 'FOREIGN KEY (quiz_id) REFERENCES academy.quizzes(id) ON DELETE CASCADE'),
      ('academy.quizzes', 'quizzes_module_id_fkey', 'FOREIGN KEY (module_id) REFERENCES academy.training_modules(id) ON DELETE SET NULL'),
      ('academy.seller_game_achievements', 'seller_game_achievements_achievement_id_fkey', 'FOREIGN KEY (achievement_id) REFERENCES academy.game_achievements(id) ON DELETE CASCADE'),
      ('academy.seller_game_achievements', 'seller_game_achievements_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.seller_game_achievements', 'seller_game_achievements_source_session_id_fkey', 'FOREIGN KEY (source_session_id) REFERENCES academy.game_sessions(id) ON DELETE SET NULL'),
      ('academy.seller_game_mission_progress', 'seller_game_mission_progress_mission_id_fkey', 'FOREIGN KEY (mission_id) REFERENCES academy.game_missions(id) ON DELETE CASCADE'),
      ('academy.seller_game_mission_progress', 'seller_game_mission_progress_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.seller_lesson_progress', 'seller_lesson_progress_lesson_id_fkey', 'FOREIGN KEY (lesson_id) REFERENCES academy.lessons(id) ON DELETE CASCADE'),
      ('academy.seller_lesson_progress', 'seller_lesson_progress_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.seller_module_progress', 'seller_module_progress_module_id_fkey', 'FOREIGN KEY (module_id) REFERENCES academy.training_modules(id) ON DELETE CASCADE'),
      ('academy.seller_module_progress', 'seller_module_progress_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.seller_score_events', 'seller_score_events_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.seller_training_plans', 'seller_training_plans_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.sellers', 'sellers_profile_id_fkey', 'FOREIGN KEY (profile_id) REFERENCES academy.profiles(id) ON DELETE CASCADE'),
      ('academy.simulation_evaluations', 'simulation_evaluations_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.simulation_evaluations', 'simulation_evaluations_session_id_fkey', 'FOREIGN KEY (session_id) REFERENCES academy.simulation_sessions(id) ON DELETE SET NULL'),
      ('academy.simulation_sessions', 'simulation_sessions_seller_id_fkey', 'FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE'),
      ('academy.simulation_sessions', 'simulation_sessions_simulation_id_fkey', 'FOREIGN KEY (simulation_id) REFERENCES academy.simulations(id) ON DELETE CASCADE')
    ) as fk(table_name, constraint_name, definition)
  loop
    if not exists (
      select 1 from pg_catalog.pg_constraint c
      where c.conrelid = v_fk.table_name::regclass and c.conname = v_fk.constraint_name
    ) then
      execute format('alter table %s add constraint %I %s', v_fk.table_name, v_fk.constraint_name, v_fk.definition);
    end if;
  end loop;
end;
$$;

-- Indexes not backing a constraint ----------------------------------------

create index if not exists idx_admin_audit_target_created on academy.admin_audit_logs using btree (target_seller_id, created_at);
create index if not exists idx_ai_generation_logs_feature_created on academy.ai_generation_logs using btree (feature, created_at desc);
create index if not exists idx_ai_generation_logs_seller_created on academy.ai_generation_logs using btree (seller_id, created_at desc);
create index if not exists idx_ai_generation_logs_session on academy.ai_generation_logs using btree (session_id);
create index if not exists idx_ai_generation_logs_status_created on academy.ai_generation_logs using btree (status, created_at desc);
create index if not exists idx_compliance_events_seller_created on academy.compliance_events using btree (seller_id, created_at);
create index if not exists idx_conversation_reviews_lead on academy.conversation_reviews using btree (lead_id);
create index if not exists idx_conversation_reviews_seller_id on academy.conversation_reviews using btree (seller_id, created_at);
create index if not exists idx_crm_records_lead on academy.crm_records using btree (lead_id);
create index if not exists idx_crm_records_seller_id on academy.crm_records using btree (seller_id, created_at);
create index if not exists idx_eva_lead_assignments_lead on academy.eva_lead_assignments using btree (lead_id);
create index if not exists idx_eva_lead_assignments_seller_day on academy.eva_lead_assignments using btree (empresa_id, seller_user_id, assigned_at desc);
create index if not exists idx_eva_lead_release_decisions_empresa_created on academy.eva_lead_release_decisions using btree (empresa_id, created_at desc);
create index if not exists idx_game_analytics_name_created on academy.game_analytics_events using btree (event_name, created_at desc);
create index if not exists idx_game_analytics_seller_created on academy.game_analytics_events using btree (seller_id, created_at desc);
create index if not exists idx_game_analytics_session on academy.game_analytics_events using btree (session_id);
create index if not exists idx_game_mission_progress_mission on academy.seller_game_mission_progress using btree (mission_id);
create index if not exists idx_game_missions_company_status on academy.game_missions using btree (company_id, status);
create index if not exists idx_game_practice_challenge_correct on academy.game_practice_attempts using btree (seller_id, challenge_id, correct);
create index if not exists idx_game_practice_seller_mode on academy.game_practice_attempts using btree (seller_id, mode, created_at desc);
create index if not exists idx_game_session_events_session_created on academy.game_session_events using btree (session_id, created_at);
create index if not exists idx_game_sessions_mission on academy.game_sessions using btree (mission_id);
create index if not exists idx_game_sessions_seller_activity on academy.game_sessions using btree (seller_id, last_activity_at desc);
create index if not exists idx_game_sessions_seller_status on academy.game_sessions using btree (seller_id, status, started_at desc);
create index if not exists idx_lead_access_logs_seller_id on academy.lead_access_logs using btree (seller_id, created_at);
create index if not exists idx_leads_assigned_status on academy.leads using btree (assigned_to, status);
create index if not exists idx_lessons_module_order on academy.lessons using btree (module_id, "order");
create index if not exists idx_profiles_email_lower on academy.profiles using btree (lower(email));
create index if not exists idx_progress_module on academy.seller_module_progress using btree (module_id);
create index if not exists idx_quiz_attempts_quiz on academy.quiz_attempts using btree (quiz_id);
create index if not exists idx_quiz_attempts_seller_id on academy.quiz_attempts using btree (seller_id, created_at);
create index if not exists idx_quizzes_module on academy.quizzes using btree (module_id);
create index if not exists idx_rate_limit_buckets_reset_at on academy.rate_limit_buckets using btree (reset_at);
create index if not exists idx_score_events_seller_created on academy.seller_score_events using btree (seller_id, created_at);
create index if not exists idx_seller_game_achievements_achievement on academy.seller_game_achievements using btree (achievement_id);
create index if not exists idx_seller_game_achievements_session on academy.seller_game_achievements using btree (source_session_id);
create index if not exists idx_seller_lesson_progress_lesson on academy.seller_lesson_progress using btree (lesson_id);
create index if not exists idx_sellers_approved_not_blocked on academy.sellers using btree (approved, blocked_until) where (approved = true);
create index if not exists idx_simulation_evaluations_seller_id on academy.simulation_evaluations using btree (seller_id, created_at);
create index if not exists idx_simulation_evaluations_session on academy.simulation_evaluations using btree (session_id);
create index if not exists idx_simulation_sessions_seller_id on academy.simulation_sessions using btree (seller_id, started_at);
create index if not exists idx_simulation_sessions_simulation on academy.simulation_sessions using btree (simulation_id);
create index if not exists idx_training_plans_seller on academy.seller_training_plans using btree (seller_id);
create unique index if not exists uq_game_missions_external_version on academy.game_missions using btree (external_id, version);
create unique index if not exists uq_game_missions_one_published_version on academy.game_missions using btree (external_id) where (status = 'published'::text);
create unique index if not exists uq_game_session_events_sequence on academy.game_session_events using btree (session_id, sequence);

-- updated_at trigger function and triggers --------------------------------

CREATE OR REPLACE FUNCTION academy.set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$function$;

revoke all on function academy.set_updated_at() from public, anon, authenticated;
grant execute on function academy.set_updated_at() to academy_app, service_role;

drop trigger if exists set_crm_records_updated_at on academy.crm_records;
create trigger set_crm_records_updated_at before update on academy.crm_records for each row execute function academy.set_updated_at();
drop trigger if exists set_eva_lead_release_policies_updated_at on academy.eva_lead_release_policies;
create trigger set_eva_lead_release_policies_updated_at before update on academy.eva_lead_release_policies for each row execute function academy.set_updated_at();
drop trigger if exists set_game_missions_updated_at on academy.game_missions;
create trigger set_game_missions_updated_at before update on academy.game_missions for each row execute function academy.set_updated_at();
drop trigger if exists set_game_profiles_updated_at on academy.game_profiles;
create trigger set_game_profiles_updated_at before update on academy.game_profiles for each row execute function academy.set_updated_at();
drop trigger if exists set_game_sessions_updated_at on academy.game_sessions;
create trigger set_game_sessions_updated_at before update on academy.game_sessions for each row execute function academy.set_updated_at();
drop trigger if exists set_leads_updated_at on academy.leads;
create trigger set_leads_updated_at before update on academy.leads for each row execute function academy.set_updated_at();
drop trigger if exists set_lessons_updated_at on academy.lessons;
create trigger set_lessons_updated_at before update on academy.lessons for each row execute function academy.set_updated_at();
drop trigger if exists set_product_prices_updated_at on academy.product_prices;
create trigger set_product_prices_updated_at before update on academy.product_prices for each row execute function academy.set_updated_at();
drop trigger if exists set_profiles_updated_at on academy.profiles;
create trigger set_profiles_updated_at before update on academy.profiles for each row execute function academy.set_updated_at();
drop trigger if exists set_quiz_questions_updated_at on academy.quiz_questions;
create trigger set_quiz_questions_updated_at before update on academy.quiz_questions for each row execute function academy.set_updated_at();
drop trigger if exists set_quizzes_updated_at on academy.quizzes;
create trigger set_quizzes_updated_at before update on academy.quizzes for each row execute function academy.set_updated_at();
drop trigger if exists set_rate_limit_buckets_updated_at on academy.rate_limit_buckets;
create trigger set_rate_limit_buckets_updated_at before update on academy.rate_limit_buckets for each row execute function academy.set_updated_at();
drop trigger if exists set_seller_game_mission_progress_updated_at on academy.seller_game_mission_progress;
create trigger set_seller_game_mission_progress_updated_at before update on academy.seller_game_mission_progress for each row execute function academy.set_updated_at();
drop trigger if exists set_seller_module_progress_updated_at on academy.seller_module_progress;
create trigger set_seller_module_progress_updated_at before update on academy.seller_module_progress for each row execute function academy.set_updated_at();
drop trigger if exists set_seller_training_plans_updated_at on academy.seller_training_plans;
create trigger set_seller_training_plans_updated_at before update on academy.seller_training_plans for each row execute function academy.set_updated_at();
drop trigger if exists set_sellers_updated_at on academy.sellers;
create trigger set_sellers_updated_at before update on academy.sellers for each row execute function academy.set_updated_at();
drop trigger if exists set_simulations_updated_at on academy.simulations;
create trigger set_simulations_updated_at before update on academy.simulations for each row execute function academy.set_updated_at();
drop trigger if exists set_training_modules_updated_at on academy.training_modules;
create trigger set_training_modules_updated_at before update on academy.training_modules for each row execute function academy.set_updated_at();

-- RLS (enabled, not forced) and policies -----------------------------------
-- Only academy_app has policies. service_role bypasses RLS; anon/authenticated
-- have neither grants nor policies.

alter table academy.academy_settings enable row level security;
alter table academy.admin_audit_logs enable row level security;
alter table academy.ai_generation_logs enable row level security;
alter table academy.compliance_events enable row level security;
alter table academy.conversation_reviews enable row level security;
alter table academy.crm_records enable row level security;
alter table academy.eva_lead_assignments enable row level security;
alter table academy.eva_lead_release_decisions enable row level security;
alter table academy.eva_lead_release_exemptions enable row level security;
alter table academy.eva_lead_release_policies enable row level security;
alter table academy.game_achievements enable row level security;
alter table academy.game_analytics_events enable row level security;
alter table academy.game_missions enable row level security;
alter table academy.game_practice_attempts enable row level security;
alter table academy.game_profiles enable row level security;
alter table academy.game_session_events enable row level security;
alter table academy.game_sessions enable row level security;
alter table academy.lead_access_logs enable row level security;
alter table academy.leads enable row level security;
alter table academy.lessons enable row level security;
alter table academy.product_prices enable row level security;
alter table academy.profiles enable row level security;
alter table academy.quiz_attempts enable row level security;
alter table academy.quiz_questions enable row level security;
alter table academy.quizzes enable row level security;
alter table academy.rate_limit_buckets enable row level security;
alter table academy.seller_game_achievements enable row level security;
alter table academy.seller_game_mission_progress enable row level security;
alter table academy.seller_lesson_progress enable row level security;
alter table academy.seller_module_progress enable row level security;
alter table academy.seller_score_events enable row level security;
alter table academy.seller_training_plans enable row level security;
alter table academy.sellers enable row level security;
alter table academy.simulation_evaluations enable row level security;
alter table academy.simulation_sessions enable row level security;
alter table academy.simulations enable row level security;
alter table academy.training_modules enable row level security;

drop policy if exists academy_app_full_access on academy.academy_settings;
create policy academy_app_full_access on academy.academy_settings as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.admin_audit_logs;
create policy academy_app_full_access on academy.admin_audit_logs as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.ai_generation_logs;
create policy academy_app_full_access on academy.ai_generation_logs as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.compliance_events;
create policy academy_app_full_access on academy.compliance_events as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.conversation_reviews;
create policy academy_app_full_access on academy.conversation_reviews as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.crm_records;
create policy academy_app_full_access on academy.crm_records as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_read on academy.eva_lead_assignments;
create policy academy_app_read on academy.eva_lead_assignments as permissive for select to academy_app using (true);
drop policy if exists academy_app_read on academy.eva_lead_release_decisions;
create policy academy_app_read on academy.eva_lead_release_decisions as permissive for select to academy_app using (true);
drop policy if exists academy_app_manage on academy.eva_lead_release_exemptions;
create policy academy_app_manage on academy.eva_lead_release_exemptions as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_read on academy.eva_lead_release_exemptions;
create policy academy_app_read on academy.eva_lead_release_exemptions as permissive for select to academy_app using (true);
drop policy if exists academy_app_manage on academy.eva_lead_release_policies;
create policy academy_app_manage on academy.eva_lead_release_policies as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_read on academy.eva_lead_release_policies;
create policy academy_app_read on academy.eva_lead_release_policies as permissive for select to academy_app using (true);
drop policy if exists academy_app_full_access on academy.game_achievements;
create policy academy_app_full_access on academy.game_achievements as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_analytics_events;
create policy academy_app_full_access on academy.game_analytics_events as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_missions;
create policy academy_app_full_access on academy.game_missions as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_practice_attempts;
create policy academy_app_full_access on academy.game_practice_attempts as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_profiles;
create policy academy_app_full_access on academy.game_profiles as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_session_events;
create policy academy_app_full_access on academy.game_session_events as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_sessions;
create policy academy_app_full_access on academy.game_sessions as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.lead_access_logs;
create policy academy_app_full_access on academy.lead_access_logs as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.leads;
create policy academy_app_full_access on academy.leads as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.lessons;
create policy academy_app_full_access on academy.lessons as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.product_prices;
create policy academy_app_full_access on academy.product_prices as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.profiles;
create policy academy_app_full_access on academy.profiles as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.quiz_attempts;
create policy academy_app_full_access on academy.quiz_attempts as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.quiz_questions;
create policy academy_app_full_access on academy.quiz_questions as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.quizzes;
create policy academy_app_full_access on academy.quizzes as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.rate_limit_buckets;
create policy academy_app_full_access on academy.rate_limit_buckets as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_game_achievements;
create policy academy_app_full_access on academy.seller_game_achievements as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_game_mission_progress;
create policy academy_app_full_access on academy.seller_game_mission_progress as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_lesson_progress;
create policy academy_app_full_access on academy.seller_lesson_progress as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_module_progress;
create policy academy_app_full_access on academy.seller_module_progress as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_score_events;
create policy academy_app_full_access on academy.seller_score_events as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.seller_training_plans;
create policy academy_app_full_access on academy.seller_training_plans as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.sellers;
create policy academy_app_full_access on academy.sellers as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.simulation_evaluations;
create policy academy_app_full_access on academy.simulation_evaluations as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.simulation_sessions;
create policy academy_app_full_access on academy.simulation_sessions as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.simulations;
create policy academy_app_full_access on academy.simulations as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.training_modules;
create policy academy_app_full_access on academy.training_modules as permissive for all to academy_app using (true) with check (true);

-- Table grants (as in production) -----------------------------------------
-- academy_app: DML on every table except the two lead-release ledgers, which it
-- only reads. service_role: all privileges. No anon/authenticated/public access.

revoke all on all tables in schema academy from public, anon, authenticated;
grant all on all tables in schema academy to service_role;
grant select, insert, update, delete on table
  academy.academy_settings,
  academy.admin_audit_logs,
  academy.ai_generation_logs,
  academy.compliance_events,
  academy.conversation_reviews,
  academy.crm_records,
  academy.eva_lead_release_exemptions,
  academy.eva_lead_release_policies,
  academy.game_achievements,
  academy.game_analytics_events,
  academy.game_missions,
  academy.game_practice_attempts,
  academy.game_profiles,
  academy.game_session_events,
  academy.game_sessions,
  academy.lead_access_logs,
  academy.leads,
  academy.lessons,
  academy.product_prices,
  academy.profiles,
  academy.quiz_attempts,
  academy.quiz_questions,
  academy.quizzes,
  academy.rate_limit_buckets,
  academy.seller_game_achievements,
  academy.seller_game_mission_progress,
  academy.seller_lesson_progress,
  academy.seller_module_progress,
  academy.seller_score_events,
  academy.seller_training_plans,
  academy.sellers,
  academy.simulation_evaluations,
  academy.simulation_sessions,
  academy.simulations,
  academy.training_modules
to academy_app;
grant select on table
  academy.eva_lead_assignments,
  academy.eva_lead_release_decisions
to academy_app;

-- Game achievements catalog (static content, same 9 rows as production) ----

insert into academy.game_achievements (id, title, description) values
  ('asked-before-offering', 'Perguntou Antes de Oferecer', 'Conduziu o diagnóstico antes de apresentar preço.'),
  ('clear-next-step', 'Próximo Passo Claro', 'Definiu participantes, objetivo e continuidade da conversa.'),
  ('decision-map', 'Mapa Completo do Decisor', 'Identificou quem sente o impacto e quem participa da decisão.'),
  ('duty-complete', 'Plantão em Dia', 'Concluiu os cinco desafios do Plantão Comercial.'),
  ('nr1-guardian', 'Guardião da NR-1', 'Explicou os limites de NR-1 e SST com segurança.'),
  ('objection-decoder', 'Objeção Decodificada', 'Concluiu as oito objeções iniciais da Arena.'),
  ('operations-reader', 'Leitor de Operações', 'Conectou pistas da operação à necessidade comercial.'),
  ('solution-architect', 'Arquiteto de Soluções', 'Concluiu os três casos do Laboratório de Soluções.'),
  ('zero-undue-promises', 'Zero Promessa Indevida', 'Concluiu a missão sem criar expectativa clínica ou regulatória incorreta.')
on conflict (id) do nothing;

commit;
