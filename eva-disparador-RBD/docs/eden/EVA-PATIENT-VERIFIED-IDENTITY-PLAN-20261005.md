# Patient verified identity correction — 2026-10-05

Status: candidate, not production proof. Base: `7548c0c41b1fa7e33bf5858900012429f0c88b4e`.

## Diagnosis and authorization

Read-only metadata showed duplicate profile contacts but a single matching confirmed native Auth patient identity. The old profile-count resolver reserved neutral challenges with no user, so those requests never invoked native Auth or the signed Send SMS hook. This explains non-delivery, not a separately uncorrelated generic browser error. No OTP/PIN, phone, CPF, user UUID, service credential or patient payload is recorded here.

The user approved a restricted patient identification repair. No account deletion, staff-access change, CPF transfer, new provider or commercial/clinical entitlement is authorized. Existing dirty work and prior untracked release receipts remain untouched.

## Bounded implementation

- Resolve the union of exact CPF linkage and confirmed native Auth phone identities before eligibility/scoping. Duplicated unverified profile contact is not phone ownership. More than one distinct native/CPF candidate denies access.
- Add `55` only to a 10/11-digit input; explicit international phone inputs must match exactly. Never remove a country prefix from a confirmed native phone.
- Preserve eligibility, company scope, rollout, rate limits, dedicated sender, native OTP verification, session gate and PIN behavior. The registration wrapper and all other native command actions delegate to their existing implementation.
- Record an unconfirmed Auth request only for the exact browser-bound, unexpired `REQUESTED` challenge. No overwrite of `SENDING`, `SENT`, `VERIFYING` or `CONSUMED`; one private audited receipt per challenge.
- Preserve neutral public `202` responses. Sanitize SDK transport exceptions; a constant private warning contains no identity or provider detail. Never automatically retry or send a real test code.

## Release boundary

`patient_verified_identity` permits exactly one forward migration, `20261005152216_eva_patient_verified_identity.sql`, plus the matching application/scheduler SHA. It also permits a preview-only run with no application or database mutation. All Edge Function, runtime environment, secret rotation, provider, callback, timer, account-reconciliation and activation mutations remain forbidden.

Require local focused tests and database contracts, independent review, full PR CI, normal merge, terminal exact main CI, exact remote migration reconciliation/dry-run and the existing production workflow. Never replay immutable history, use `--include-all`, publish a dirty operational workspace, or bypass main certification.

## Evidence separation

Local tests are not delivery proof. Deployment is not successful authenticated patient access. Final certification must identify the deployed main SHA, migration receipt, unchanged Function inventory/environment, healthy app/scheduler pair, and a fresh human-confirmed OTP/login journey. A blank CPF on the confirmed patient account remains blank; fixing phone login does not transfer another account's CPF or grant clinical readiness.
