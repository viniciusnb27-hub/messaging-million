begin;

-- Yatta Academy Game: NPC negotiations (versioned NPCs, server-side negotiation
-- state and events) and human review of automated grades.
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23,
-- read-only, because the cutover SQL was applied from another machine and never
-- committed (supabase_migrations.schema_migrations has this version with empty
-- statements). Production already has this version recorded, so this file is
-- never re-applied in production; it exists only so the repository and fresh
-- databases (CI/db-local replay) match production.
--
-- Scope: tables academy.game_npcs, academy.game_negotiations,
-- academy.game_negotiation_events, academy.game_grade_reviews (columns,
-- constraints, FKs, indexes, comments, RLS + academy_app_full_access policy,
-- updated_at triggers, grants as on the other academy tables) and index
-- academy.idx_game_missions_negotiation_published.
--
-- Assignment note: the catalog does not say which of 100500/100600 created each
-- object. game_grade_reviews is placed here because its comment ties it to
-- negotiations ("uma revisao por negociacao"); it may have shipped with
-- 20261023100500_yatta_academy_game_progression in the original SQL.

-- Tables ------------------------------------------------------------------

create table if not exists academy.game_npcs (
  id uuid default gen_random_uuid() not null,
  npc_key text not null,
  company_id text default 'mobimedical'::text not null,
  version integer not null,
  status text default 'draft'::text not null,
  data_json jsonb default '{}'::jsonb not null,
  content_hash text,
  simulation_id uuid,
  published_at timestamp with time zone,
  created_by text,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  constraint game_npcs_pkey PRIMARY KEY (id),
  constraint game_npcs_npc_key_check CHECK ((npc_key ~ '^[a-z0-9][a-z0-9-]*$'::text)),
  constraint game_npcs_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'archived'::text]))),
  constraint game_npcs_version_check CHECK ((version > 0)),
  constraint game_npcs_simulation_id_fkey FOREIGN KEY (simulation_id) REFERENCES academy.simulations(id) ON DELETE SET NULL
);

create table if not exists academy.game_negotiations (
  id uuid not null,
  seller_id uuid not null,
  company_id text not null,
  shop_id text not null,
  npc_id text not null,
  npc_version integer not null,
  mission_id uuid not null,
  mission_key text not null,
  mission_version integer not null,
  simulation_session_id uuid,
  status text default 'active'::text not null,
  end_reason text,
  ai_mode text not null,
  start_idempotency_key text not null,
  state_json jsonb not null,
  transcript_json jsonb default '[]'::jsonb not null,
  pending_turn_json jsonb,
  version integer default 1 not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  ended_at timestamp with time zone,
  constraint game_negotiations_pkey PRIMARY KEY (id),
  constraint game_negotiations_seller_id_start_idempotency_key_key UNIQUE (seller_id, start_idempotency_key),
  constraint game_negotiations_ai_mode_check CHECK ((ai_mode = ANY (ARRAY['model'::text, 'fallback'::text]))),
  constraint game_negotiations_check CHECK (((status = 'ended'::text) = (end_reason IS NOT NULL))),
  constraint game_negotiations_end_reason_check CHECK ((end_reason = ANY (ARRAY['close_accepted'::text, 'npc_left'::text, 'turn_limit'::text, 'compliance_blocked'::text, 'player_ended'::text]))),
  constraint game_negotiations_mission_version_check CHECK ((mission_version > 0)),
  constraint game_negotiations_npc_version_check CHECK ((npc_version > 0)),
  constraint game_negotiations_status_check CHECK ((status = ANY (ARRAY['active'::text, 'ended'::text]))),
  constraint game_negotiations_version_check CHECK ((version > 0)),
  constraint game_negotiations_id_fkey FOREIGN KEY (id) REFERENCES academy.game_sessions(id) ON DELETE CASCADE,
  constraint game_negotiations_mission_id_fkey FOREIGN KEY (mission_id) REFERENCES academy.game_missions(id) ON DELETE RESTRICT,
  constraint game_negotiations_seller_id_fkey FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE,
  constraint game_negotiations_simulation_session_id_fkey FOREIGN KEY (simulation_session_id) REFERENCES academy.simulation_sessions(id) ON DELETE SET NULL
);

create table if not exists academy.game_negotiation_events (
  id uuid default gen_random_uuid() not null,
  negotiation_id uuid not null,
  kind text not null,
  seq integer not null,
  idempotency_key text not null,
  result_json jsonb not null,
  created_at timestamp with time zone default now() not null,
  constraint game_negotiation_events_pkey PRIMARY KEY (id),
  constraint game_negotiation_events_negotiation_id_idempotency_key_key UNIQUE (negotiation_id, idempotency_key),
  constraint game_negotiation_events_negotiation_id_kind_seq_key UNIQUE (negotiation_id, kind, seq),
  constraint game_negotiation_events_kind_check CHECK ((kind = ANY (ARRAY['turn'::text, 'hint'::text, 'end'::text]))),
  constraint game_negotiation_events_seq_check CHECK ((seq > 0)),
  constraint game_negotiation_events_negotiation_id_fkey FOREIGN KEY (negotiation_id) REFERENCES academy.game_negotiations(id) ON DELETE CASCADE
);

create table if not exists academy.game_grade_reviews (
  id uuid default gen_random_uuid() not null,
  session_id uuid not null,
  seller_id uuid not null,
  idempotency_key text not null,
  status text default 'pending'::text not null,
  reason text not null,
  criteria_json jsonb default '[]'::jsonb not null,
  original_grade integer not null,
  revised_grade integer,
  decision text,
  became_approved boolean,
  reviewer_central_user_id text,
  reviewer_note text,
  seller_applied_at timestamp with time zone,
  created_at timestamp with time zone default now() not null,
  resolved_at timestamp with time zone,
  updated_at timestamp with time zone default now() not null,
  constraint game_grade_reviews_pkey PRIMARY KEY (id),
  constraint game_grade_reviews_decision_check CHECK ((decision = ANY (ARRAY['kept'::text, 'raised'::text]))),
  constraint game_grade_reviews_only_up CHECK (((revised_grade IS NULL) OR (revised_grade >= original_grade))),
  constraint game_grade_reviews_original_grade_check CHECK (((original_grade >= 0) AND (original_grade <= 100))),
  constraint game_grade_reviews_reason_check CHECK (((char_length(reason) >= 10) AND (char_length(reason) <= 600))),
  constraint game_grade_reviews_resolution CHECK ((((status = 'pending'::text) AND (decision IS NULL) AND (resolved_at IS NULL)) OR ((status = 'resolved'::text) AND (decision IS NOT NULL) AND (revised_grade IS NOT NULL) AND (resolved_at IS NOT NULL)))),
  constraint game_grade_reviews_reviewer_note_check CHECK (((reviewer_note IS NULL) OR (char_length(reviewer_note) <= 600))),
  constraint game_grade_reviews_revised_grade_check CHECK (((revised_grade >= 0) AND (revised_grade <= 100))),
  constraint game_grade_reviews_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'resolved'::text]))),
  constraint game_grade_reviews_seller_id_fkey FOREIGN KEY (seller_id) REFERENCES academy.sellers(id) ON DELETE CASCADE,
  constraint game_grade_reviews_session_id_fkey FOREIGN KEY (session_id) REFERENCES academy.game_sessions(id) ON DELETE CASCADE
);

comment on table academy.game_npcs is 'Yatta Academy Game: NPCs versionados (dados ficticios). Versao publicada e imutavel; edicao pelo root admin com auditoria em admin_audit_logs.';
comment on table academy.game_negotiations is 'Yatta Academy Game: negociacao com NPC (estado e transcript do servidor). id = game_sessions.id; projecao em simulation_sessions.';
comment on table academy.game_negotiation_events is 'Yatta Academy Game: um evento por turno, dica ou fim de negociacao, chaveado pela idempotency key.';
comment on table academy.game_grade_reviews is 'Yatta Academy Game: pedidos de revisao humana de nota automatizada (LGPD art. 20). Uma revisao por negociacao; a nota so sobe.';

-- Indexes not backing a constraint ----------------------------------------

create index if not exists idx_game_grade_reviews_status_created on academy.game_grade_reviews using btree (status, created_at desc);
create index if not exists idx_game_missions_negotiation_published on academy.game_missions using btree (company_id, external_id) where ((status = 'published'::text) and ((definition_json ->> 'kind'::text) = 'negotiation'::text));
create index if not exists idx_game_negotiation_events_negotiation_created on academy.game_negotiation_events using btree (negotiation_id, created_at);
create index if not exists idx_game_negotiations_mission on academy.game_negotiations using btree (mission_id);
create index if not exists idx_game_negotiations_seller_created on academy.game_negotiations using btree (seller_id, created_at desc);
create index if not exists idx_game_negotiations_seller_shop_status on academy.game_negotiations using btree (seller_id, shop_id, status, created_at desc);
create index if not exists idx_game_negotiations_simulation_session on academy.game_negotiations using btree (simulation_session_id);
create index if not exists idx_game_npcs_company_status on academy.game_npcs using btree (company_id, status);
create index if not exists idx_game_npcs_simulation on academy.game_npcs using btree (simulation_id);
create unique index if not exists uq_game_grade_reviews_idempotency on academy.game_grade_reviews using btree (seller_id, idempotency_key);
create unique index if not exists uq_game_grade_reviews_session on academy.game_grade_reviews using btree (session_id);
create unique index if not exists uq_game_npcs_key_version on academy.game_npcs using btree (npc_key, version);
create unique index if not exists uq_game_npcs_one_published on academy.game_npcs using btree (npc_key) where (status = 'published'::text);

-- updated_at triggers -------------------------------------------------------

drop trigger if exists set_game_grade_reviews_updated_at on academy.game_grade_reviews;
create trigger set_game_grade_reviews_updated_at before update on academy.game_grade_reviews for each row execute function academy.set_updated_at();
drop trigger if exists set_game_npcs_updated_at on academy.game_npcs;
create trigger set_game_npcs_updated_at before update on academy.game_npcs for each row execute function academy.set_updated_at();

-- RLS: only academy_app has policies; service_role bypasses RLS ------------

alter table academy.game_grade_reviews enable row level security;
alter table academy.game_negotiation_events enable row level security;
alter table academy.game_negotiations enable row level security;
alter table academy.game_npcs enable row level security;

drop policy if exists academy_app_full_access on academy.game_grade_reviews;
create policy academy_app_full_access on academy.game_grade_reviews as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_negotiation_events;
create policy academy_app_full_access on academy.game_negotiation_events as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_negotiations;
create policy academy_app_full_access on academy.game_negotiations as permissive for all to academy_app using (true) with check (true);
drop policy if exists academy_app_full_access on academy.game_npcs;
create policy academy_app_full_access on academy.game_npcs as permissive for all to academy_app using (true) with check (true);

-- Grants (as in production): academy_app DML, service_role all, nothing else.

revoke all on table
  academy.game_grade_reviews,
  academy.game_negotiation_events,
  academy.game_negotiations,
  academy.game_npcs
from public, anon, authenticated;
grant all on table
  academy.game_grade_reviews,
  academy.game_negotiation_events,
  academy.game_negotiations,
  academy.game_npcs
to service_role;
grant select, insert, update, delete on table
  academy.game_grade_reviews,
  academy.game_negotiation_events,
  academy.game_negotiations,
  academy.game_npcs
to academy_app;

commit;
