# CI DB7 commission fixture reconciliation

- Task: `MOBIMEDICAL_CI_COMMISSION_FIXTURE_20260905`.
- Base: `290500ec7e26ba22b54412d45c047c10976561ce`.
- Capsule: `3d308796e10de294019cc74b5b92fe8dee3238d15c784f46e5e07b6e886cd0c6`; validated with base and AGENTS authority. This hash excludes `capsule_hash` and hashes compact parsed JSON, not literal file bytes.
- Evidence: [CI 33977178970](https://github.com/yattatecnologia-stack/eva-disparador/actions/runs/33977178970). Coverage passed; migration reset completed; pgTAP failed in `eva_v11_db7_sales_commission.test.sql:135`, `Sem acesso ao preview de comissao`. The run executed 67 database test files and reported 1354 tests; the failing fixture planned 30 but stopped after 11. Build/E2E/deploy were not completed.
- Cause: synthetic seller/plan existed without an active company and company membership required by the newly hardened commission preview. This is test setup drift, not authority to relax the guard.
- Change: add the synthetic auth user, active company and seller membership; preserve all 30 original assertions and add missing/inactive membership denials, for 32 planned tests. Existing transaction/rollback and fixture-only replication setup remain.
- Ownership: Luna wrote only the test; root reviewed the diff and validated capsule hashes. No commission runtime, prices, calculations, financial facts or policies were changed.
- Validation: `git diff --check` passed. A read-only schema export from the existing local EVA database to a new isolated database was attempted after confirming no foreign servers; restore stopped with `permission denied to set parameter log_min_messages`. No source database was modified or data copied. The attempt is not a pgTAP pass. Full-schema remote pgTAP certification remains required; do not claim the failed CI is green from source inspection alone.
- State: `FIXTURE_RECONCILED_CERTIFICATION_PENDING`; production remains blocked by the unified handoff gates.
