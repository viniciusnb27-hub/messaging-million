# EVA Finance authority provenance

The V11 DB3 compatibility block does not introduce a second Finance domain.

Its fallback schema is reconciled from:

- production project `cuzhggjtfamlhdvbzafj` via read-only information_schema / pg_catalog inspection;
- recovery PR #41 (`codex/eva-finance-native`), especially `20260731200012_eva_finance_core.sql` and `20260801010000_eva_finance_internal_lifecycle.sql`.

Rules:

1. Production EVA Finance tables/data remain authoritative.
2. Compatibility DDL uses `CREATE TABLE IF NOT EXISTS` / `ADD COLUMN IF NOT EXISTS` only.
3. RLS is enabled on local fallback authorities.
4. The compatibility block intentionally does not recreate authenticated browser policies.
5. Do not copy the old `20260731200012` migration into the consolidated history: production schema has the Finance domain, but that migration version is not recorded in production migration history.
6. Local DB reset must reproduce the authority required by V11 without causing a future production `db push` to re-run the old recovery migration.
