# Privacy Retention Workflow

This database lane adds owner-requested privacy workflows without automatically deleting application data.

## Owner-facing flow

- Owners submit requests through `public.submit_privacy_request(request_type, scope, idempotency_key)`.
- `public.privacy_requests` is read-only to authenticated owners through RLS.
- Open requests are idempotent per owner, request type, and idempotency key.

Supported request types:

- `export`
- `erasure`

## Internal-only flow

The following functions are intended for service-role jobs only:

- `public.place_privacy_legal_hold_for_service(...)`
- `public.release_privacy_legal_hold_for_service(...)`
- `public.claim_privacy_requests_for_service(...)`
- `public.resolve_privacy_request_for_service(...)`
- `public.refresh_retention_candidates_for_service(...)`
- `public.claim_retention_candidates_for_service(...)`
- `public.resolve_retention_candidate_for_service(...)`

The retention path is candidate-based only:

- It identifies records older than 12 months.
- It records candidates in `private.retention_candidates`.
- It never deletes or anonymizes source rows by itself.
- Active legal holds move candidates to `held` instead of processing.

## Audit trail

Audit entries are written to `private.privacy_audit_events` for:

- privacy request creation and status changes
- legal hold placement and release
- retention candidate detection and status changes

## Notes

- Older subject-phone privacy helpers introduced in a concurrent migration are explicitly revoked from authenticated and service-role access by the final lockdown migration.
- The duplicate `pipeline_sellers_pipeline_seller_key` constraint is removed because the table already has a primary key on `(pipeline_id, seller_id)`.
