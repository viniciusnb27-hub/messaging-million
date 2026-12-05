# EVA V11 — LUNA lanes

Luna handles bounded/mechanical work only. Do not change financial formulas, authorization architecture, migrations, queue semantics or production effects.

## LUNA / UI — UI1

- Use existing EVA components and visual language.
- Replace V11 scaffolds with cards/tables/forms only after the owning read-model contract exists.
- Build loading/empty/error/degraded/freshness states.
- Keep management modules in the drawer; do not redesign the whole navigation.
- Do not fetch raw private data from the browser.
- No new business rules inside React components.

## LUNA / QA — T1

- Expand fixtures and repetitive tests from contracts supplied by Sol/Terra lanes.
- Add unit tests for boundary values, rounding, stale/fresh states and UI gating.
- Add E2E navigation for enabled/disabled feature flags.
- Add negative UI tests for seller/franchise scope.
- Never rewrite a failing business rule to make a test pass; report the mismatch to the owning lane.

## Required checks

- format
- typecheck
- targeted tests
- no new secret/PII fixtures
- no hardcoded production IDs in reusable code
