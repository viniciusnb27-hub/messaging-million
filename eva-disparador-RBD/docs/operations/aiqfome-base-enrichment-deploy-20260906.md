# Aiqfome base enrichment — deploy runbook

> The private overlay is published and locked. Remote reconciliation on
> 09/09/2026 confirmed the Aiqfome migration package and its three Functions;
> it did not confirm a collector, secret, ACK, cron or captured data. The
> backend/nightly revision is described in
> [the incremental worker runbook](aiqfome-backend-nightly-20260907.md).

## What this deploy does

It deploys a **disabled private overlay**. It never creates CRM leads, changes
the existing base, sends a message, or starts source capture. The integration
only accepts an already-authorized opaque base reference plus an exact Aiqfome
identity (`city_source_key`, numeric `source_store_id`, and canonical URL).
It appends source-versioned observations in `private`.

Exact identity is automatic. Name-only, city-only, changed URL and duplicate
identity are not matches; they return `NO_MATCH` or `REVIEW_REQUIRED` and are
recorded in the private review queue.

## Required deployment order

1. Reconcile remote migration/function state read-only. Do not replay history
   and do not use `--include-all`. The current production package is already
   present; a later correction must be a new forward migration.
2. Deploy a replacement Function only from a certified candidate SHA. It uses
   gateway `verify_jwt = false` because it is an internal batch endpoint; its
   handler has no CORS path and requires its own constant-time secret check.
3. Store `AIQFOME_BASE_ENRICHMENT_SECRET` (32–4096 UTF-8 bytes) in the secret
   manager. Set `AIQFOME_BASE_ENRICHMENT_BASE_KEYS` to a JSON array of exact
   authorized base namespaces, e.g. `["existing-base"]` (example, not an
   approved real namespace). Missing/invalid configuration fails closed and
   requests outside this list are denied. Do not put secret values in Git,
   logs, screenshots or command history.
4. Leave `AIQFOME_BASE_ENRICHMENT_ENABLED` absent/false and leave the ACK
   absent. A deployed endpoint remains locked and performs no write/fetch.

## Activation and canary (separate approval)

Activation requires a written decision covering source terms, purpose, base
adapter owner, permitted fields, retention, cadence and reviewer. Then set:

```text
AIQFOME_BASE_ENRICHMENT_ENABLED=true
AIQFOME_BASE_ENRICHMENT_ACK=ADDITIVE_BASE_CONFIRMED
```

Invoke only from the internal adapter with `x-eva-internal-secret`; the payload
must contain the opaque base key/reference/revision and exact catalog identity.
Start with at most 20 already-linked base records. Verify a repeated invocation
does not duplicate a version, a changed identity goes to review, and neither
CRM nor campaigns gained rows. Only then approve a scheduler/cadence.

## Certification evidence

Require candidate full SHA, PR/CI, applied migration receipt, published Function
receipt, function configuration receipt, secret-presence check without value,
authorized negative call, authenticated canary receipt and matching `/readyz` /
release header. A local test or a Function deployment alone is not activation.
