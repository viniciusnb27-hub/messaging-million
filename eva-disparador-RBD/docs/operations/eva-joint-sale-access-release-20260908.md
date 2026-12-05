# EVA / MobiMedical / LSX / Aiqfome — joint application candidate

## Scope and release boundary

One consolidated application release; MobiPedidos is explicitly excluded.
Base: `876ed18e597d69b0b93166b8980ff59ccb53b5eb`.
The candidate reuses the existing Supabase Auth, CRM, Finance V11 inbox/payment
correlation, product/entitlement, and native clinical authorities. It does not
restore the legacy LSX magic-link, gateway, webhook, or a second financial ledger.

The reviewed manifest is
`docs/eden/specs/eva-mobimedical-sale-access-edge-release-20260908.json`.
It enumerates seven changed/new Edge Functions and ten additive migrations with
SHA-256 hashes. The application, these functions, and the reconciled migrations
must come from the same final certified Git SHA. Packaging is not deployment or
activation, and the manifest does not grant production authority.

## Delivered internal flow

1. An operator uses the existing accepted-sale preparation with the approved
   offer, actual acceptance/identity message references and reviewed customer.
   Saved drafts/receipts can be resumed after reload through the same customer.
2. Explicit checkout acknowledgement plus the independent runtime and finance
   gates allow one durable checkout claim. The browser cannot supply price,
   provider URL or customer identity to the issuance command.
3. Known failure before any provider POST may retry the same canonical intent,
   including after reload, only after all current gates and immutable data are
   revalidated. Any uncertain provider outcome or failed persistence after a
   successful provider receipt remains `UNKNOWN`, never blind retry. Expired
   dispatch reservations become GET-reconcilable, not issuable again.
4. A verified Asaas receipt atomically binds the installment and the existing
   canonical payment correlation. Only the existing processed `PAYMENT_RECEIVED`
   inbox record activates the paid benefit. `CONFIRMED` is insufficient; replay
   does not duplicate the payment/benefit; refund suspends it. The monthly PA
   window starts at the verified receipt time, not checkout preparation time.
5. The buyer uses native EVA authentication, verified email, exact purchase CPF
   and explicit consent to the configured version of the approved terms.
   Registration does not imply provider creation or paid access.
6. The provider adapter validates current paid entitlement, active identity/link,
   product and agent configuration. It checks an exact patient before and after
   the atomic claim, issues at most one minimal creation POST when absent, and
   verifies the final identity through an exact GET receipt. A provider timeout
   requires GET-only reconciliation. Revocation or suspended benefit before
   completion cannot produce `VERIFIED`.
7. Nonstaff patients receive only their authorized native health context.
   Another patient, another actor, or a revoked link cannot read the snapshot.
   Patient-facing projections omit internal metadata, idempotency keys and
   provider references.

## LSX provider contract verified on 2026-09-08

Source: authenticated official API documentation at
<https://portal.mobimedical.com.br/painel/api/>. Reading the documentation did
not invoke a patient API or rotate any token.

- Creation requires name and CPF. The native adapter sends the minimum data and
  `no_email: true`. This suppresses the welcome email; it does **not** establish
  that the provider creates no password/account. The adapter never exposes a
  provider password or uses it as EVA authentication.
- The documented lookup uses `cpf`, `page` and `page_size`, with an envelope
  containing `count`, `next`, `previous`, and `results`. A CPF filter can be
  partial, so a server-side match alone is not evidence of exact identity.
- Verification requires one complete result, no additional page, positive
  integer patient ID, exact normalized CPF, active status and holder identity.
  The creation response is not accepted as proof. Ambiguous, duplicate,
  malformed, inactive or wrong-CPF results fail closed.
- Provider calls use the approved origin only, no redirects, a 15-second timeout
  and a bounded streamed response. Import preview uses the same documented
  envelope but remains preview-only; it does not import patients or create links.

## Aiqfome boundary

The existing private, append-only catalogue/enrichment package is integrated with
an owner-only status surface. Source identity, observations and provenance remain
additive. Ambiguity remains a review/no-match state. The package does not install
a timer, collect a source, overwrite CRM/contact records, create leads or send
messages. Independent internal secrets and enable flags remain required.

The three unshipped Aiqfome migration copies were repackaged with new CLI-generated
versions `20260908161627`, `20260908161632`, `20260908161635`, preserving their
dependency order. Original preparation-branch history is unchanged. The candidate
does not insert old versions behind already-applied production history.

## Local evidence and remaining certification

- Disposable PostgreSQL, synthetic data only: 259 assertions across ten suites,
  including the unchanged 27 authorization negatives and 28 onboarding-readiness
  assertions, plus 60 native self-scope assertions. Every suite rolls back.
- Full CI exposed legacy delegate/readiness regressions and three seed-dependent
  fixtures. The pending candidate preserves the authorized null-link readiness
  response, requires active companies, and retains both entitlement and
  `org.read` checks for delegates. The generic command catalogue remains
  `org.read`; exact native self-service records `self` only after ownership
  validation. The three new fixtures resolve the actual product UUID by code.
- All ten pending migrations install in order on a fresh disposable baseline
  clone. Its historical command/reason seed subset was loaded verbatim from the
  original migrations for the unchanged authorization test; this local fixture
  setup is not remote migration replay or a substitute for CI's no-seed reset.
- The full inventory validates 94 Edge Functions; all 94 pass Deno type checking.
- Application TypeScript passes. Focused runtime/UI tests cover provider creation,
  GET-only reconciliation, authorization and preserved checkout state.
- Production build and full formatting pass; full lint reports zero errors.
- The broad application run completed with 1,651 passing tests and two 5-second
  timeouts in unchanged Lead Vault tests. Both affected Lead Vault files then
  passed isolated, with unchanged assertions/time limits. After the final
  persisted-status recovery adjustment, all 13 checkout UI tests passed.
- The offline Aiqfome pipeline also passes real PostgreSQL concurrency, immutable
  source/reference/receipt checks and the Python queue → Edge handler → SQL
  integration. Its disposable container has no network or published ports.
- Independent Terra review found no new concrete finance recovery/scope defect.
  Independent Luna review found no manifest/hash/workflow discrepancy. These
  were read-only checks, not substitutes for terminal same-SHA CI.
- Full regression and final Git-SHA certification must be terminal PASS before
  promotion. Interrupted or timed-out runs are not certification evidence.
- No real charge, patient creation, appointment, message, source collection,
  remote migration, provider activation or production application deploy occurred
  during this implementation wave.

## Required release sequence

### Forward-only publication failure policy

The product owner explicitly authorized correcting the existing production
procedure before this joint deployment. `scripts/deploy-production-vps.sh` now
preserves the current runtime on pre-cutover failures and stops only its own
unpublished candidates. Once the first proxy write begins, a partial write is
treated as ambiguous cutover: never restore the historical proxy, restart the
previous scheduler, or stop the candidate. The previous scheduler is stopped to
avoid leaving both schedulers running. A nonzero exit and a private, metadata-only
`*.failed-forward-only` receipt identify the SHA, phase and verification state;
they do not claim that publication succeeded. Active release state is written
only after the public readiness header matches the candidate SHA.

Failures after cutover require inspection and a newer certified forward fix.
Prior containers, proxy copies and release artifacts are retained for forensic
comparison only, never as deployment targets. The regression executes the full
shell against isolated synthetic commands, including partial proxy writes,
public-header mismatch, state-write/cleanup failures and same-SHA no-op.

### Publication gates

1. Finish local regression/format/lint/build and review the exact scoped diff;
   record the candidate full SHA and same-SHA quality result.
2. Reconcile current main and remotely fetched migration/function history once.
   If production, policy or authority changed, refresh the compatibility receipt.
3. Require the existing isolated migration runner's exact linked dry-run. Compare
   the actual pending list with this manifest. Any extra, missing or backfilled
   version blocks apply. Never use `--include-all`, repair history, prune remote
   functions, or weaken the runner to pass reconciliation.
4. After explicit production approval and terminal same-SHA CI, use the existing
   production workflow with `edge_manifest=joint_sale_access_20260908`; apply only
   the reviewed pending migrations/functions and publish the application once.
   Do not mutate runtime environment or rotate scheduler secrets as a side effect.
5. Require `/readyz` release/header equality, matching web/scheduler release labels,
   authenticated native route proof, and narrow read-only backend evidence.
   A merge or successful build alone is not deployment proof.

## Separate activation decisions — not code defects

Before real native enrollment, the product owner must supply the approved terms
document HTTPS URL and immutable version. The admin UI records this through the
audited configuration command without toggling provider gates. No legal text or
version has been invented by engineering.

Real checkout requires explicit financial authorization, approved account/offer
configuration and the exact real customer/transaction. Native patient creation
additionally requires both `EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED=true` and
`EVA_CLINIC_REAL_EFFECTS=1`, plus an explicitly authorized subject and consent.
Publishing the code is not authorization to enable these effects.

Keep the first real end-to-end test separately bounded. Record provider receipt,
canonical received payment, exact benefit/identity and authenticated patient
access. If uncertainty appears, preserve `UNKNOWN`, inspect receipts, and apply
a new forward fix; never replay an uncertain POST or deploy an older release.
