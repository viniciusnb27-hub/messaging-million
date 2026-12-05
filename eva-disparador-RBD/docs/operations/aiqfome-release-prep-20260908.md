# Aiqfome release preparation — 2026-09-08

## Candidate

This preparation branch is based on `origin/main` at
`e9abaafa7f23d3eef10ff7f25fb4db9639018fcc`. It selectively carries the
Aiqfome migrations, private Edge Function handlers, local-only worker
templates, focused tests, and the associated operational documents from the
historical preparation lane. It deliberately excludes captured data,
artifacts, source-collection utilities, and every clinical, CRM, campaign,
provider, financial, or production configuration change.

## Current state

The package is a Git integration candidate only. It is not a deployment
candidate and it does not authorize a Supabase migration, Edge Function
publication, secret configuration, timer installation, source request, or
activation. The catalogue and enrichment handlers remain fail-closed: they
reject browser origins and require their independent enable flag, exact
acknowledgement, and internal secret before accepting metadata.

## Local evidence

- The integration started from the current `origin/main` baseline.
- Migration filenames were reconciled against the tracked remote baseline;
  their timestamps do not collide with tracked migrations.
- The offline scheduler suite passed: `18` tests, with no source traffic.
- TypeScript unit tests and isolated PostgreSQL checks remain required after
  project dependencies are installed in the release lane.

## Gates for a later deployment decision

1. Clinic analysis has a recorded completion decision.
2. Supabase migration history and Function inventory are read remotely and
   reconciled before any apply; immutable history is never replayed.
3. The local TypeScript and disposable PostgreSQL suites pass on the final
   candidate SHA.
4. A reviewer verifies the S2S secret receipt and negative authorization
   behavior without exposing or creating a secret in Git.
5. A separate written authorization approves any deployment. Activation,
   source collection, timer installation, and CRM/contact effects stay
   separately disabled and require their own decisions.
