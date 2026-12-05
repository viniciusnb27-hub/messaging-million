# EVA Academy import gate

This runbook defines a serial, audited cutover contract. It is not a production command.

## Foundation contract

Before exporting or staging any row, the service-only importer must call
`private.eva_academy_foundation_contract()` and require an exact match:

- `version`: `2.0.0`
- `fingerprint`: `c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2`
- `checksum.version`: `sha256-canonical-hash-lf-v1`
- `sourceEntities`: the following fixed, ordered set of 34 authoritative entities:

  `academy_settings`, `admin_audit_logs`, `ai_generation_logs`, `compliance_events`,
  `conversation_reviews`, `crm_records`, `game_achievements`, `game_analytics_events`,
  `game_missions`, `game_practice_attempts`, `game_profiles`, `game_session_events`,
  `game_sessions`, `lead_access_logs`, `leads`, `lessons`, `product_prices`, `profiles`,
  `quiz_attempts`, `quiz_questions`, `quizzes`, `rate_limit_buckets`, `schema_migrations`,
  `seller_game_achievements`, `seller_game_mission_progress`, `seller_lesson_progress`,
  `seller_module_progress`, `seller_score_events`, `seller_training_plans`, `sellers`,
  `simulation_evaluations`, `simulation_sessions`, `simulations`, `training_modules`.

The contract RPC is granted only to `service_role`; `anon` and `authenticated` cannot inspect
the private import contract or raw staging evidence.

For every entity, compute the manifest checksum exactly as:

```sql
encode(
  digest(
    coalesce(string_agg(canonical_hash, E'\n' order by legacy_row_id), ''),
    'sha256'
  ),
  'hex'
)
```

`canonical_hash` is the lowercase 64-character SHA-256 supplied for each canonical row. Ordering
is ascending by `legacy_row_id`; the delimiter is one LF byte between hashes and there is no
trailing delimiter. A zero-row entity must still be present with count `0` and checksum
`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`.

## Audited sequence

1. Produce an encrypted immutable backup of `current_yatta-academy-postgres-data`; record only a
   non-secret immutable reference and its SHA-256.
2. Start an isolated, no-network, read-only clone. Export typed canonical NDJSON plus the exact
   34-key counts/checksums manifest. Do not log values, identifiers, emails, CPFs, passwords,
   token-bearing URLs, connection strings, row payloads, or sensitive counts.
3. Check recovered non-empty baselines against the immutable snapshot, but never substitute an
   older report for the current export. `seller_training_plans` and `game_practice_attempts`, like
   every other contract entity, remain mandatory even when their count is zero.
4. Canonical profile rows must populate `subject_central_user_id` from legacy
   `profiles.central_user_id`. Resolve every learner only by exact `central_user_id` to an existing
   `public.profiles.central_user_id`; require zero missing and zero duplicate source links. Never
   insert into `auth.users`, `profiles`, identity, finance, or commission tables. Whitelist only
   published curriculum fields into Academy content; raw legacy rows remain private evidence.
5. Materialize the review-only candidate through `supabase migration new`, run
   `supabase db reset --local --no-seed`, and execute all 77 pgTAP assertions locally. The tracked
   candidate must remain outside `supabase/migrations`.
6. In a disposable Supabase branch, register the exact foundation version/fingerprint, immutable
   backup evidence, and complete manifest before staging canonical rows with a service-only job.
   Staging is append-only and accepts only the 34 contract entity names.
7. Call `private.eva_academy_verify_import_batch`. It materializes zero-row entities, performs
   bidirectional 34/34 key parity, count/checksum parity, and missing/duplicate/unresolved identity
   checks. Continue only when it returns `verified: true`, an empty `mismatches` array, and zero
   identity-link errors. Any discrepancy rejects the whole batch without a user-facing write.
8. Only after a separately reviewed hydration procedure and exact post-hydration parity may the
   Academy feature flag be considered for a company-scoped canary. Queue, provider, finance, and
   commission gates remain OFF throughout.

Seller-facing RPCs require authoritative seller eligibility plus `academy.learn`; team progress
requires assigned-team scope plus `academy.team.read`; company progress requires authorized
selected-company membership/role plus `academy.company.read`. Every Academy RPC also requires the
server-side `eva.academy` flag, whose default remains OFF.
