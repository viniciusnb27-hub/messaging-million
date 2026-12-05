# EVA final unification — discovery and source-of-truth report

Status: discovery completed; migration, auth cutover and deployment blocked by explicit evidence gates.

## Fixed references

- EVA repository: `yattatecnologia-stack/eva-disparador`
- Approved starting point and remote `main`: `df8602ea3212cfcdb212005f0757ce3e6125995b`
- Academy repository `main`: `a352d6a79c3921eccd9d911ceaac02380108d206`
- Divergent deployed Academy branch commit: `6d88af9a2e3fd73a8678fedb9745aea6311a0dc5`
- Sanitized discovery workflow run: `31546392709`
- Sanitized artifact SHA-256: `4b46ad78082dcb1948b3b42e752b39a5c82ffdce82f1529f5180adb8dd87c7a1`

No local uncommitted source was used.

## Confirmed architecture

EVA currently has a Supabase session layer, but the normal login still redirects through the legacy Yatta portal. The portal produces `/api/sso/token`; EVA consumes it through `/auth/portal-session` and then establishes a Supabase session. The existing direct `eva-auth-login` path is present but is not the normal Login page flow.

Academy is not an internal EVA module at the approved base. The sidebar calls `academy-sso-handoff` and leaves EVA. The deployed Academy commit accepts `POST assertion`, while its `GET` handler redirects to `/login?sso=legacy_get_disabled` using the incoming request origin. EVA sends a GET containing `sso_token`. This protocol mismatch explains the observed `0.0.0.0/login?sso=legacy_get_disabled` loop when the upstream request origin is the container listener.

## Live Academy source discovery

The production VPS contains two Academy application candidates:

- `yatta-academy-eva-sso-candidate`, image `yatta-academy:eva-sso-candidate-a352d6a79c39`, running;
- `yatta-academy-security-candidate`, image `yatta-academy:security-20260729`, repeatedly restarting.

Both are configured with `ACADEMY_DATABASE_URL`, but the URL points to a Docker-local hostname that does not match any existing container or network alias. Connection fails with `EAI_AGAIN`. The documented containers `yatta-academy-postgres`, `yatta-academy` and `academy` are absent.

The VPS does contain the orphan Docker volume `current_yatta-academy-postgres-data`. The workflow mounted the original volume read-only, copied it into an isolated temporary Docker volume, started PostgreSQL 16 on the clone with no network, opened read-only sessions, collected aggregate evidence, and removed the temporary container and volume. It did not start or modify the original database volume.

This volume is the strongest proven historical Academy source of truth. It contains 34 public tables and 9 schema migration records.

## Historical data parity baseline

| Entity                       | Rows | SHA-256                                                            |
| ---------------------------- | ---: | ------------------------------------------------------------------ |
| training_modules             |    9 | `e9bf03f45a1995239c562a49cb5444fd6f8a1e4f67ed817377238732cba5fcdb` |
| lessons                      |   37 | `f4ee830de61d3392ebd3c9e31eebf553075186c7332191ef4aaa423d0cc6605a` |
| seller_module_progress       |  155 | `e035283ab9a6a42777787f7a7eb27b024d3691a66d026c23151356407eca975c` |
| seller_lesson_progress       |   34 | `25ff1175f68ceb717ea7999a0fce26cf51e5a3ca724595b3ffd71ddb181e17e5` |
| quizzes                      |    1 | `c022e75de5eb433938e37811dc68c14ba136ddf2c58d1aded567e20a58c559fa` |
| quiz_questions               |   40 | `35441eeb4ffcfa87b6d4bc1f93d6908f8404cc8c6a15b077801c4b33de22b5e8` |
| quiz_attempts                |    8 | `b34638e3c01ae3fc898f87966c92434c20b7a84e11eb203a02e528225600f96a` |
| simulations                  |    8 | `582db6422cf709da1a4150a6350f888fb100d14e4c515da8349da6f531d1461e` |
| simulation_sessions          |   16 | `66cadb60eb64fb6e693a8e71c056ceeb83f8579acb6943287ed36bc6feef5ca7` |
| simulation_evaluations       |    3 | `a567e24cc83d0bdfd15f12cfd18a9a1f89aff70bc7bd74e7dea5dc1d9a2f68fe` |
| game_missions                |    1 | `cbff9669e25912f43d7513ca74e1777da5af82750ef9efc4df73340ef1653c72` |
| game_sessions                |    7 | `0601d12d7332834523813ba693d891f63e66c91bb4e6a0335fc0007155c5c2ba` |
| game_session_events          |   24 | `de1c20b0bf68fcfec9ea2e7421e5c2f8b82878b086d5f6881b47ede2d0dec8f4` |
| seller_game_mission_progress |    1 | `00e04812b50501887f29f187aeb8d234e0b6873871dc4ce51b219f3ca530c84b` |
| game_profiles                |    5 | `c558c47b239ca45cee1e3545cbc7c8c243b718895113d97b385cf81ebda1bc82` |
| game_achievements            |    9 | `60afcdaf8340fcf3d6ec9f292ec2c107e00cca96e11f3440119bd03c3481eebb` |
| seller_game_achievements     |    3 | `ae60a22fb799722fc131e4b352e784efc5a4e306f7ac81d7f16c42a197b0ad39` |

The source contains 18 Academy profiles. Aggregate identity checks found 0 missing `central_user_id` values and 0 duplicate `central_user_id` values. No identifiers, names, emails, CPFs, passwords or secret values were emitted.

## Identity and authorization requirements

- Existing `auth.users.id` values remain authoritative and must never be replaced.
- Import must use an append-only, idempotent identity-link ledger. Academy UUIDs and `central_user_id` are evidence inputs, not replacement Supabase identities.
- No migration may insert or update passwords, CPF, email, `auth.users`, compensation or remuneration data.
- Emanuel and Ingrid may receive Academy enrollment/progress links only after exact identity matching; no finance or commission profile is allowed.
- Ricardo must remain global client plus Mondri-only owner/admin membership; no global C-Level derivation may be introduced.
- Raul and the deleted test seller must not be recreated.

## Gates that remain closed

The Supabase project is active, but repeated management-plane read queries for tables, migrations, advisors and aggregate SQL terminated with database connection timeouts during this run. Therefore the following live assertions are not yet proven and no schema migration was applied:

- `eva.queue_kernel` is OFF;
- zero campaigns are running;
- WhatsApp, email, ERP, Salvy and Asaas external effects are disabled;
- `finance_posting` and `sales_commission` are OFF;
- Emanuel and Ingrid have zero remuneration/commission records;
- live role/membership invariants for Ricardo, Juliana and the other named users still match the approved matrix.

An immutable encrypted backup is also not yet proven. The orphan source volume remains untouched, but a GitHub artifact and temporary clone are not a WORM backup.

## Required next sequence

1. Restore stable read access to the Supabase production database and prove every safety assertion above with aggregate-only output.
2. Create and independently verify an encrypted immutable backup of `current_yatta-academy-postgres-data`.
3. Implement additive Academy schema, RLS, append-only link/import ledgers, deterministic parity and pgTAP on a review branch.
4. Import from the read-only snapshot; require exact per-entity counts/checksums and zero unresolved or ambiguous identity links.
5. Add internal EVA Academy routes and real RPC-backed UI; keep flags OFF.
6. Implement Supabase-primary login behind runtime flags, retaining portal recovery only for missing sessions; prohibit external portal/Academy/`0.0.0.0` navigation in tests.
7. Run full CI, security, exact-SHA staging and production smoke. Only then may the same immutable SHA be deployed and runtime flags switched.

## Decision

Cutover, migration, import and production deployment are blocked. Advancing them now would violate the requested parity, backup and external-effect gates. No legacy data was deleted, no users were created or changed, no provider was called, no campaign or queue was started, and no production release was deployed.
