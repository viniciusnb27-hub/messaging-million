# Invoice lookup permission — focused certification

Task: `EVA_INVOICE_PERMISSION_FIX_20260912`.
Base: `d90ff6dd228bdc305165a1793e8b51b77e62ccb1`.
Candidate identity is the Git commit containing this document and the exact hashes below.

## Boundary and scope

The sole signature `public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)`
is SECURITY DEFINER and returns financial details for caller-supplied company/phone.
Production metadata confirmed explicit EXECUTE for anon/authenticated/service_role.
No customer invoice was queried. The fix revokes PUBLIC, anon and authenticated,
preserves service_role and changes neither function body nor business data.
Owner/superuser administrative privilege is not a public client capability.
No frontend or Edge Function directly invokes this RPC in the current repository.

Migration SHA256: `5e88c92c9fdc1695ade0e9a780b4a4fb85d375ba421a961997a45fd072faa1ee`.
Test SHA256: `a81ab1558caffb346032869610f3070db4f2152f1eaea20b0de72d90cd2b2683`.
Original function definition MD5: `e466edd354b1f1e6641dd9c96945a40d`.

## Executed verification

- Pre-patch pg_prove: 16 assertions, exactly four failures (5, 6, 8, 9): anon and
  authenticated still execute, and their calls fail to raise permission denied.
  Twelve legitimate/structural controls passed. Session 41991, exit 1 retained.
- Applied only the new migration to the dedicated synthetic PostgreSQL 17.6 lab.
- Post-patch same pg_prove: 16/16 PASS, session 73628, exit 0.
- Full database pg_prove `--ext .sql --recurse /tests/database`: 92 files,
  1,925 assertions, PASS, session 6856, 24 seconds. Transactions roll back fixtures.
- Applying the same ACL migration a second time succeeds, session 90808, exit 0.
- Controls prove service_role receives the correct earliest eligible existing
  invoice, formatted/normalized phone equivalence, company isolation, null/no-match
  behavior, unchanged payment rows/count and exact original definition hash.
- `eva-final-business-operating-system.sh check` and
  `eva-ci-quality-storm-remediation.sh check`: PASS, session 90310; 36 mandatory
  components and repository formatting verified. An initial shell lacked Node;
  execution resumed with the already installed Node 22.23.2, without dependency changes.
- `bun run eva:fast`: PASS, session 5290: formatting, TypeScript, 3 impacted test
  files/17 assertions and build. No package installation or policy weakening.
- Capsule authority/dependency/fact-pack hashes match, git diff --check PASS.
- Independent pre-patch Luna investigation and fresh post-patch Luna review:
  no concrete surviving bypass or compatibility regression. Terra owns SQL fixtures.

## Same-source evidence and classifier reconciliation

This delta contains only one ACL migration, its SQL regression and declared task
documents. Source, Edge Functions, workers, dependencies, lockfile, Dockerfile,
configuration and historical migrations are unchanged from the certified base.
The prior base receipt is `.artifacts/yatta-lab/release-decision-d90ff6dd.json`:
334 unit files/1,735 tests (including separately recovered worker startup),
96 Deno entrypoints, 38 synthetic browser checks, worker types, lint and Linux build.
These are reused as unchanged-code evidence, not represented as new suite runs.
The owning database suite was rerun in full for this security/financial change.

Automatic fast classification includes UNKNOWN for untracked historical artifacts
and task documents outside its heuristic path mapping. Manual complete inventory
resolves these as preserved evidence and capsule-authorized docs; SQL is
DATABASE/SECURITY/FINANCIAL, HIGH change risk with zero unresolved compatibility
findings after the tests above. No classifier or threshold was altered.
`eva:passport` warned WORKTREE_DIRTY before commit, as expected; it is not release
evidence. `eva:next` selected an older 718ff737 failure artifact, not the current
successful fast receipt. The old artifact remains preserved and is not relabeled.

## Publication gate

This document alone does not publish. Exact committed SHA, delta secret scan,
unchanged origin/main, migration hash and a separate explicit release decision
must be reconciled before applying the single new production migration.
After publication verify metadata only: anon/authenticated false, service_role
true, no PUBLIC EXECUTE and unchanged definition hash; recheck advisors.
Do not replay historical migrations or redeploy unchanged Edge Functions.
Do not activate campaigns, send messages, create charges or replay queue jobs.
Global security clearance and real sale/payment/access completion are not claimed.
