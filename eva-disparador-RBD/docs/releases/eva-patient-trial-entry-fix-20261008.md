# Patient trial entry forward fix — 2026-10-08

## State

Local correction under validation. This document is not production publication proof.
Current previously verified production release: `9e2425305e366cb67903aac86f637095184db435`.

## Confirmed defect

`eva_patient_self_registration_bind_account` completes registration and intentionally
scrubs the challenge's transient `route_empresa_id`. The clinical trial context
incorrectly required that scrubbed field on the completed challenge. A valid newly
registered native patient could therefore receive negative trial eligibility.

The forward migration `20261008053857_eva_patient_trial_completed_registration_scope.sql`
uses the durable native account/company binding for the same completed registration
owner, preserving the completed consent, native device/session proof, CPF, clinical
configuration, prior financial lifecycle, and single-trial checks. It does not
backfill patient records, retain transient registration data, or create LSX accounts.

## Patient presentation

- Explicitly eligible: first free consultation, with consent before the P.A. click.
- Active paid coverage: P.A. entry, including patients without a pre-existing LSX link.
- Confirmed identity and no free eligibility: plan options, without asserting that a
  consultation has already occurred.
- Missing identity: CPF confirmation; unknown or failed eligibility is not treated
  as a consumed trial.
- Successful CPF confirmation refreshes clinical eligibility as well as plan context.

LSX provisioning remains a background consequence of the patient's authenticated,
consented P.A. action. Signup and reading this page do not trigger it.

## Publication boundary

The proposed `patient_trial_entry_20261008` release contains only the new trial
context migration and application publication, with no Edge Function deployment,
finance migration, provider activation, secret mutation, or runtime flag changes.
It requires the owner's additional migration authorization, exact current-main SHA,
successful required CI, scoped remote dry-run, application/version verification,
and a fresh authenticated patient smoke test. No clinical consent or charge should
be submitted by the release operator on behalf of the testing patient.

Financial activation is a separate restricted release and remains unverified; this
trial-entry correction does not prove the payment cycle operational.

## Local verification completed

- 39/39 new pgTAP assertions using the real account binder and its scrubbed challenge.
- 81/81 existing trial regression assertions; all database fixtures rolled back.
- Red/green counterproof: without the forward fix, eligibility remained false and
  consented preparation raised `patient_clinic_trial_denied`; with it, all assertions passed.
- 61/61 focused patient UI tests, including hiding purchase options while the native
  free consultation is explicitly available.
- 4/4 new release-scope contract tests, with the finance scope preserved separately.
- TypeScript, formatting, `git diff --check`, and the superior business OS gate passed.

These are local validation results, not successful main CI, migration application,
provider delivery, or a production patient consultation.
