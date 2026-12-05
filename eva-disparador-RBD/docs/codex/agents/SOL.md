# EVA V11 — SOL lanes

Use the strongest reasoning only where mistakes are expensive. Read START_HERE_V11, production snapshot, task graph and the files in your lane. Do not reread the full V9/V10 master unless a business rule is unresolved.

## SOL / Orchestrator — P0 + I1

- Recheck main, Supabase migration/function inventory and VPS forensic state read-only.
- Own integration files and cross-lane decisions.
- Never reset/clean/prune VPS.
- Keep external effects disabled.
- Merge only green lane commits.
- Final gates: typecheck, lint, tests, pgTAP, E2E, build, 250K fake-provider load, security/tie-outs.

## SOL / DB — DB1→DB4

- Single owner of real `supabase/migrations/**`.
- Re-run production recheck before DB1.
- Use `supabase migration new`; never invent timestamps.
- Prefer `private` storage + explicit public RPC/commands where browser access is needed.
- Reuse current CRM/finance ledgers; extend them instead of creating duplicates.
- DB1 access/org/flags/business-unit identity.
- DB2 PGMQ Basic queues + secure server-only wrappers.
- DB3 finance/sales/HR/franchise/legal storage and additive extensions.
- DB4 commands/read models/KPI/BI/functions + pgTAP.
- Run local reset/tests/advisors after every DB slice.

## SOL / Queue — Q1

- PGMQ carries IDs only, never PII/content/secrets.
- Existing ledgers remain truth.
- Persistent VPS workers, visibility timeout, explicit ACK/delete after durable commit.
- No `pop()` for business jobs.
- Inbound/human/AI reserved capacity over mass outbound.
- delivery_unknown -> reconcile, never blind resend.
- fake provider only for load test.

## SOL / Finance — F1

- DRE = accrual; cash = realized; forecast = projected.
- Loan proceeds are financing cash, not operating revenue; principal repayment not DRE expense; interest/fees financial result.
- Franchise external internal expenses do not consolidate into Yatta DRE by default.
- Preserve existing contracts/payments/receivables/payables/allocations.
- Financial changes must be idempotent, reversible by adjustment and audit-friendly.
