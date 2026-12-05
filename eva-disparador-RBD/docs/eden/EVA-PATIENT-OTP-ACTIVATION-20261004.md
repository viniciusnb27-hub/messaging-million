# Isolated patient registration OTP activation

Scope: the existing connected MobiMedical sender ending in 4160, not the new
Salvy number. The Salvy activation and Aiqfome work remain outside this release.

## Owner authorization

Reference: `chat:patient-registration-owner-approval-20261004`.
The product owner requested finishing the patient portal for tests and
homologation, asked to resolve the remaining publication work, and then confirmed
“resolva o que falta e termine” after the existing 4160 sender and isolated
registration route were proposed. This reference documents that operational
instruction; it does not replace individual patient consent or prove clinical
completion.

## Narrow release procedure

1. Certify the candidate with the required complete CI; merge through the normal
   repository gates. Certify the exact resulting `origin/main` SHA again.
2. Run `deploy-production.yml` on that SHA with
   `edge_manifest=patient_self_registration_20260928`,
   `preview_migrations=true`, and all publication/activation switches false.
   The reconciliation must select only the new pending migration
   `20261004013427`; do not replay the two historical registration migrations.
3. Publish with that same manifest and SHA, `apply_migrations=true`,
   `deploy_edge_functions=true`, `deploy_application=true`, and
   `activate_patient_registration=true`. Confirmation is
   `ENABLE_PATIENT_SELF_REGISTRATION_OTP`. Keep runtime recovery, credential
   rotation, clinic-return changes and Aiqfome activation false.
4. Supply only the organization/product/device/authorized actor identifiers and
   this authorization reference in `patient_registration_spec`. The management
   credential stays in the existing protected workflow secret; never put it in
   the specification, Git, receipts or messages.

## Isolation and verification

The service-only configuration command records an idempotent command and audit
event. It creates a registration-only agent with no device binding, campaign,
inbound reply scope, message job, LLM key or prompt. It changes only the two
registration metadata keys, preserving the clinical default and clinical effect
switches. Partial or invalid explicit metadata fails closed.

Existing cryptographic keys are preserved; only missing keys are generated. Only
the self-registration Edge flags and the first-access OTP scheduler worker switch
and interval are enabled. Legacy OTP delivery, campaigns, replies, consultations,
payments and Salvy provisioning are not enabled by this operation.

The route, missing keys and scheduler file are prepared first without enabling
Edge delivery. The two Edge flags are opened only after the immutable release
passes its healthy/public/matching-scheduler verification. A failed deployment
does not newly enable delivery; prepared configuration remains auditable for a
forward fix. An already-enabled installation is not implicitly disabled.

For a forward-only recovery after preparation succeeds but a later step fails,
the script reconciles the canonical executed configuration command by the same
organization, product, canonical actor, exact approved payload and READY result.
Only a unique matching command may be replayed with its original idempotency
key; the server still revalidates the actor and current route. Ambiguity or any
payload/result divergence fails closed. The publication SHA remains the newly
certified current `origin/main`; replaying an applied command never deploys an
older application SHA. Secret writes accept an empty successful response body
and are followed by a mandatory JSON inventory read; GET and RPC responses must
still be valid JSON.

After release, verify exact public `/releasez` and `/readyz` SHA, matching healthy
web/scheduler containers, one assigned connected route, the configuration audit,
and unchanged unrelated Function inventory. Observe the worker without printing
phone numbers, tokens, CPF, passwords or codes.

Readiness is not delivery proof: a real owner-selected recipient must complete
the signup in the patient portal and confirm receipt. The patient enters CPF,
password and OTP directly; those values must not be collected in chat. No real
recipient is invented or reused from a different integration test.
