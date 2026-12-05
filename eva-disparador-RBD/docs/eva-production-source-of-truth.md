# EVA production source of truth

## Authority

`YattaTecnologiaTI/eva-disparador` is the only authorized source for:

- EVA frontend and server runtime;
- Supabase migrations for project `cuzhggjtfamlhdvbzafj`;
- Supabase Edge Functions for that project;
- CRM, native ERP, Cofre, campaigns, agents, MCP/integrations and dispatch modules;
- production and staging deployment scripts;
- function inventory and JWT policy.

No other repository may publish to the EVA Supabase project or build the EVA production image.

## Final implementation authority — 2026-08-18

The next and final functional implementation before real tests is governed by:

- `docs/eden/EDEN-EVA-FINAL-IMPLEMENTATION-ALL-IN-20260818.md`;
- `docs/eden/specs/eva-final-implementation-all-in-20260818.yaml`;
- `docs/eden/EDEN-EVA-PRODUCTION-EXECUTION-CACHE-20260818.md`;
- `scripts/eden/eva-final-implementation-all-in.sh`.

Older one-shot, SUB10, batch, rehearsal and super-implementation documents are harvest/audit sources only.

## Related repositories / runtimes

- `install-with-ease`: legacy, read-only reference. Never deploy.
- `GestorUsuarios`: historical identity/portal compatibility source. The normal EVA flow is Supabase-direct; Portal/Central must not be restored as the login authority. Any remaining compatibility caller must be explicitly proven and retired forward-only when replaced.
- `yattaacademy`: historical/external Academy runtime reference only. Academy in the final EVA is internal and Supabase-authenticated; no parallel auth/database authority may be reintroduced.
- `gestor-clinica`: Clinic runtime may remain a domain runtime, but it must not own EVA identity or EVA database objects. Supabase remains identity authority.

## Production release topology

The official production release model is immutable by SHA:

- public readiness: `https://crm.yattatecnologia.com/readyz`;
- the response must expose `X-EVA-Release` matching the active full Git SHA;
- clean release source: `/opt/evadisparador/release-source`;
- immutable release worktrees: `/opt/evadisparador/releases/<sha>`;
- exactly one managed web and one matching scheduler must use the same release SHA;
- stable Caddy sits behind Traefik;
- production deploy/verification is defined by `.github/workflows/deploy-production.yml`, `scripts/deploy-production-vps.sh` and `scripts/verify-production-vps.sh`.

Do not use a dirty persistent checkout as deployment authority.

## Current production divergence rule

Historical read-only snapshots proved that production Supabase can contain migrations/functions ahead of Git, including finance, Cofre governance, Salvy and compatibility/runtime objects. The exact current remote state is volatile and must be captured **once** at the start of the final execution; it must not be inferred from an old snapshot.

Until that one-time reconciliation is complete:

1. Do not prune remote Edge Functions.
2. Do not reapply migrations by filename alone.
3. Do not deploy from legacy repositories.
4. Treat old recovery/rehearsal branches as harvest sources, not deployable branches.
5. Compare current `main` to remote authorities once and classify each delta.
6. Reserve migration timestamps only after reading real remote history.
7. Preserve unexpected remote Functions until source/config/owner/callers are understood.

## Existing authorities to preserve

The final implementation must reuse/extend existing production authorities rather than create parallel engines.

### CRM

`crm_leads` is the lead/ownership/routing/lifecycle authority. No second lead table.

### Pipeline

`pipeline_stages` is the stage authority. Extend additively when needed.

### Commercial teams

`commercial_teams` is the current supervisor/manager/franchise linkage authority. Existing MobiMedical team/supervision must be reused rather than duplicated.

### Finance

Preserve and extend the single Finance V11 authority around existing objects such as:

- `eva_finance_contracts`;
- `eva_finance_payments`;
- `eva_finance_receivables`;
- `eva_finance_payables`;
- `eva_finance_sales_allocations`;
- `eva_finance_commission_rules`;
- `eva_finance_franchise_programs`.

No second ledger, journal or wallet writer.

### Access

`user_roles` and operation-scoped permissions/memberships remain inputs to the final capability model. New positions/capabilities/product authorization are additive and fail-closed; existing grants are not removed until negative tests prove safe replacement.

## Unique-authority invariants

The final EVA must have one authority for each concern:

- identity: Supabase Auth;
- tenant/company membership and authorization: EVA membership/capability/RLS;
- product authority: EVA Product Registry/Product Context;
- CRM lead authority: existing CRM authority;
- finance ledger: Finance V11;
- policy: Policy Arbiter;
- agents: Agent Registry/Orchestra;
- MCP: EVA MCP Control Plane;
- dispatch: single approved EVA dispatch authority;
- integrations/effects: Integration Registry + Effect Registry;
- canonical business/engineering knowledge: Eden/GitHub.

Notion is an operational knowledge surface and governed MCP integration, not a second canonical truth.

## Deletion/retirement policy

Do not delete a container, function, migration, route, table, workflow or repository merely because it is absent from `main`. Classify it first:

- **Keep active:** used by current production traffic/workers.
- **Harvest/port then retire:** behavior is required but authority must move into final EVA.
- **Retire after verification:** duplicate/legacy component has no remaining caller and a tested replacement.
- **Audit-only:** preserve historical evidence outside the active execution path.

Final implementation includes logical retirement/deny/redirect of superseded authorities, but never blind deletion of production evidence.

## Required release gate

A production release is valid only when all of the following agree:

- exact Git SHA from `main`/approved release commit;
- web image label and `/readyz` release header;
- matching scheduler image label;
- Supabase migration history;
- Edge Function inventory and JWT settings;
- Caddy/Traefik routes;
- auth/session behavior;
- CRM/Finance/dispatch/integration smoke relevant to the release;
- no unexpected real external effect.

The final implementation target `EVA_FINAL_RUNTIME_READY_FOR_REAL_TESTS` is **not** itself a production/GO-LIVE claim.

## Declaração operacional de consentimento da base de leads

Em 14/08/2026, o responsável pelo produto declarou que a base de leads atualmente em escopo para o piloto EVA possui consentimento para o contato comercial planejado. Esta declaração cobre a base existente naquele escopo e evita reabrir a mesma pergunta operacional durante gates subsequentes.

Ela não substitui controles técnicos: cada envio continua sujeito a isolamento de empresa, campanha autorizada, supressões, opt-out, deduplicação, janela/limite e ao único boundary de dispatch aprovado. Leads novos, importações futuras, identidades não vinculadas ao tenant ou opt-outs posteriores dependem da fonte autoritativa.

Antes de qualquer canário real, a EVA deve materializar elegibilidade na origem autoritativa do lead; parâmetros livres de fila nunca são prova de consentimento.
