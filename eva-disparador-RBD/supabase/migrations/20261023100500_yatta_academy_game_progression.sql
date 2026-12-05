begin;

-- Yatta Academy Game: mission progression (stars, best XP, closing time) on
-- academy.seller_game_mission_progress.
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23,
-- read-only, because the cutover SQL was applied from another machine and never
-- committed (supabase_migrations.schema_migrations has this version with empty
-- statements). Production already has this version recorded, so this file is
-- never re-applied in production; it exists only so the repository and fresh
-- databases (CI/db-local replay) match production.
--
-- Scope: columns best_stars, closed_at, best_xp_value and their CHECK constraints.
--
-- Assignment note: the catalog does not say which of 100500/100600 created each
-- object. Only these progression columns are attributed here by name;
-- academy.game_grade_reviews (one review per negotiation, per its comment) is
-- recorded in 20261023100600_yatta_academy_game_negotiations.sql.

alter table academy.seller_game_mission_progress
  add column if not exists best_stars smallint default 0 not null,
  add column if not exists closed_at timestamp with time zone,
  add column if not exists best_xp_value integer default 0 not null;

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
    where conrelid = 'academy.seller_game_mission_progress'::regclass
      and conname = 'seller_game_mission_progress_best_stars_check'
  ) then
    alter table academy.seller_game_mission_progress
      add constraint seller_game_mission_progress_best_stars_check CHECK (((best_stars >= 0) AND (best_stars <= 3)));
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
    where conrelid = 'academy.seller_game_mission_progress'::regclass
      and conname = 'seller_game_mission_progress_best_xp_value_check'
  ) then
    alter table academy.seller_game_mission_progress
      add constraint seller_game_mission_progress_best_xp_value_check CHECK ((best_xp_value >= 0));
  end if;
end;
$$;

commit;
