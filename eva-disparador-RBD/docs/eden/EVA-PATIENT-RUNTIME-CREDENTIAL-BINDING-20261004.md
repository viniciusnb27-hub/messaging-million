# Patient web runtime — existing credential binding

This is an explicitly authorized incident correction, not a provider activation,
key generation/rotation, database migration or Edge Function publication.
The human authorized correction of the patient portal credential binding,
server transport compatibility and application publication in this chat on
2026-10-04. Existing global keys and SSO configuration must remain unchanged.

## Evidence and scope

The active web service key succeeds at REST (`200`) but is refused by the
worker's exact internal credential comparison (`401`, `ok:false`). Receiving
an OTP does not prove completion of registration. The earlier public-key proof
using REST OpenAPI root was incorrect: that endpoint requires a secret key.
The existing modern publishable key instead passes Auth settings (`200`), while
a deliberately invalid key fails (`401`). Do not classify public REST root
`401 Secret API key required` as an invalid public credential.

The new protected workflow `patient-runtime-credential-binding.yml` requires
exact current `origin/main`, terminal successful main CI, explicit confirmation
`BIND_EXISTING_PATIENT_RUNTIME_KEYS`, existing canonical cutover owner UUID,
human authorization reference, reason and Actions run/attempt. A fixed SELECT
executed through the privileged Management channel revalidates that owner against
the active rollout and profile. The API parameter is `read_only:false` because
the restricted read-only role cannot execute the canonical private authority
helpers. These existing SQL/STABLE helpers contain only SELECT queries. This is
not arbitrary SQL or a database write: no DML, DDL, migration or grant is allowed.
HTTP lookup failure and invalid/denied authority fail closed before reading keys
or opening SSH; upstream response bodies never enter logs.

Only these patient-specific server labels in
`/opt/evadisparador/production/runtime.env` may be added or updated:
`EVA_PATIENT_AUTH_PUBLISHABLE_KEY`, `EVA_PATIENT_AUTH_SERVICE_KEY`. Existing
`SUPABASE_*`, `VITE_*`, every unrelated byte and external-effect flag stay
unchanged. Missing overrides are appended atomically with the original line
delimiter; repeated binding is idempotent. The BFF prefers these overrides but
retains its legacy fallback. Neither secret key is exposed to the client.
This file is shared by EVA/CRM/patient; this operation does not replace global
keys used by SSO or administrative clients. `scheduler.env`, URLs, remote secrets,
Auth hooks, PIN policy, providers and other Functions remain outside the scope.

## Proof before write

Read only the single active existing `default` publishable/secret pair through
the Management API, with matching types and modern prefixes; never create a key,
fall back to a stale legacy pair, or choose arbitrarily among candidates. Require
the publishable key to pass read-only Auth settings and an invalid public key to
fail. Require the secret key to pass read-only REST root. Require the service credential to
reach the worker's payload rejection (`400`, `ok:false`) and an invalid credential
to be denied (`401`). The fixed `DIAGNOSTIC_INVALID` purpose fails before any RPC
or send. Never substitute an empty worker body, which is the real batch path.
If the existing pair fails, stop before any configuration write; do not repair
the failure by changing Edge secrets or bypassing authentication. Privileged
BFF RPC and registration calls carry the service key in `apikey`, not the public
key. Modern secret keys are not JWTs and are not sent as Bearer. Legacy fallback
retains service-key Bearer for compatibility. Patient calls retain their own
session JWT in Authorization and the public key in apikey.

References: Supabase's [OpenAPI public-access change](https://supabase.com/changelog/42949-breaking-change-removing-access-to-openapi-spec-via-the-anon-key)
does not affect normal Data API operations. Its [modern-key migration guide](https://supabase.com/docs/guides/getting-started/migrating-to-new-api-keys)
distinguishes API keys from user JWTs and documents apikey transport for service calls.

The Management token remains on the runner. Necessary API keys travel only over
pinned encrypted SSH stdin, never arguments, logs or artifacts. The owner process
holds the same deployment lock, checks parent/file ownership, non-symlink path,
single-link regular file and mode `0600`. Exclusive private backup, atomic rename
and non-secret audit receipt preserve recoverability. Errors and uploaded receipts
are restricted to enumerated non-secret data.

## Application publication and completion gate

After a successful staging receipt, use `deploy-production.yml` with the same
new immutable exact-main SHA and `deploy_application=true`. All other mutation
inputs are false; `edge_manifest=pr156_full` selects no Edge publication when
`deploy_edge_functions=false`. Use normal forward deployment, not same-SHA
`runtime_recreate`: the corrected BFF must enter a fresh image build. Public
VITE values remain unchanged because the native patient flow uses this BFF.

The normal deployment recreates the scheduler from its unchanged configuration;
it does not repair scheduler credentials. Check release/health/header equality,
web credential probes and preserved provider/function inventory. The remaining
human smoke is a new OTP entered privately by the patient, account completion,
then native OTP login and authenticated patient route. Never describe a staging
receipt or anonymous HTTP health response as completed patient registration.
