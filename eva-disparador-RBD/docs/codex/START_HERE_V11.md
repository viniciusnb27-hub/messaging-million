# EVA V11 — START HERE

## Objective

Use the precompiled foundation to reduce EVA implementation time. Do not start by re-reading V9/V10.

## Source

- repo: `yattatecnologia-stack/eva-disparador`
- branch: `agent/eva-v11-precompiled-foundation`
- base main observed: `0d77c0ba10ee7d275a746a639dda6209dd599191`
- production Supabase: `cuzhggjtfamlhdvbzafj`

## Read first

1. `docs/codex/eva-v11-status.json`
2. `docs/codex/eva-v11-db-manifest.json`
3. `docs/codex/eva-v11-tasks.json`
4. your lane prompt under `docs/codex/agents/`
5. only the extraction/spec file for your lane

## First commands on VPS

```bash
git status --short
node scripts/eva-v11-doctor.mjs
bash scripts/eva-v11-bootstrap-worktrees.sh
node scripts/eva-v11-next.mjs
```

Never run reset/clean/prune to obtain a clean VPS checkout. Preserve and classify pre-existing changes first.

## What is already implemented in this branch

- V11 routes wired into `src/App.tsx` behind module gates;
- V11 routes bypass legacy role allowlists and are authorized by flag + capability;
- V11 modules appear in sidebar only when authorized and enabled;
- Seller Home, DRE, Franchise Finance and Executive BI pages are precompiled against typed read models;
- generic V11 RPC client, formatting, loading/error/empty states;
- runtime/capability/feature flag contracts and business-unit scope target;
- commission/franchise/debt/tender business rules and unit tests;
- persistent Bun queue worker loop/config/systemd/env;
- existing Evolution/UAZAPI provider reused directly by Bun worker;
- blast domain rules extracted plus exact extraction map;
- AI worker compatibility-first migration map;
- DB1–DB4 SQL candidates + production preflight + pgTAP candidate;
- Mobi org/business-unit seed candidate resolving identities by slug/email;
- Sol/Terra/Luna lane prompts and VPS worktree bootstrap.

## Database path — only Sol DB lane

Run the read-only preflight first:
`docs/codex/sql-candidates/v11_preflight_schema_contract.sql`

Then materialize only through Supabase CLI using `supabase migration new` and the order in `docs/codex/eva-v11-db-manifest.json`:

1. DB1 access/org/business-unit identity + runtime scope + Mobi seed
2. DB2 PGMQ secure foundation
3. DB3 management domains
4. DB4 commands/read models/BI

SQL candidate filenames are not migration history and must never be pushed directly by timestamp invention.

## Queue lane

Read:

- `docs/codex/eva-v11-blast-extraction-map.md`
- `docs/codex/eva-v11-ai-worker-extraction-map.md`

The provider adapter and pure blast rules already exist. Focus on repositories, atomic allocator/capacity reservation, durable state, reconciliation and handler registry.

## Model lanes

- Sol: orchestrator, DB, queue, finance, integration/security
- Terra: sales, governance/RH/goals, franchise, legal, BI
- Luna: bounded UI, fixtures, repetitive tests and polishing

## Release rules

- all V11 flags remain OFF when installed;
- no global external effects;
- fake provider only for 250K qualification;
- Mobi canary only after safety gates and explicit GO;
- current Edge/legacy paths remain rollback authorities until parity is proven.
