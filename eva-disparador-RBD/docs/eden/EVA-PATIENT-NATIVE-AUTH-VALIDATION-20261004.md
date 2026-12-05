# Patient native Auth local verification

The native BFF protocol test is opt-in and must use a fresh disposable Supabase
stack. It creates synthetic identities and records a synthetic local cutover.
Never point it at production or a shared development database.

## Inputs and local stack

- `EVA_PATIENT_NATIVE_LOCAL_TEST=true` explicitly enables the integration test.
- `EVA_PATIENT_NATIVE_LOCAL_CLI` selects the Supabase CLI executable; defaults to
  `supabase` on PATH.
- `EVA_PATIENT_NATIVE_LOCAL_WORKDIR` is the disposable stack directory.
- The stack project ID must be `eva_patient_native_auth_20261004`, API port
  `58621`, database port `58622`, and shadow database port `58620`.
- Copy the repository migrations into that stack and replay them with local
  database reset only. Run the test once per reset.
- Copy `tests/fixtures/patient-native-auth-config.toml` as its `supabase/config.toml`
  and set `EVA_NATIVE_AUTH_SYNTHETIC_PROVIDER_TOKEN` to an unused synthetic value.
- Enable SMS signup and confirmation, set the native test OTP for synthetic
  phone `5511999000001` to `654321`, and configure the Before User Created hook
  URI `pg-functions://postgres/public/eva_patient_auth_before_user_created`.
- Enable the Send SMS hook URI
  `pg-functions://postgres/public/eva_patient_auth_local_delivery_stub`.
  The test creates that local-only function; it returns an empty JSON object and
  performs no delivery. The function is not part of a production migration.
- If the local CLI requires a configured SMS provider to expose phone Auth,
  use synthetic unused Twilio values only while the local PostgreSQL Send SMS
  hook is enabled. No real provider credentials are needed or permitted.

Run `vitest run tests/unit/patient-native-auth-protocol.local.test.ts` with the
above environment. Normal test runs skip it. Every HTTP request made by the test
is constrained to `http://127.0.0.1:58621`; the disposable container name is fixed.
The test does not output native tokens, cookies, or local API credentials.

## Evidence boundary

The test verifies native GoTrue OTP issuance/verification, a real `auth.sessions`
row, PostgREST command visibility, native bearer rejection without BFF proof,
encrypted server-side credential storage, PIN setup, durable lock, invalid PIN,
unlock, logout, and rejection of the revoked native refresh token. It also checks
that public phone signup is blocked by the configured database hook while phone
Auth itself is enabled.

The transport receipt is explicitly stubbed. This is not evidence of WhatsApp
delivery, Uazapi activation, a production deployment, or a real patient session.
Production activation separately requires the exact release SHA, successful CI,
scoped migration and five-function publication, explicit C-Level authorization,
hook configuration/readback, runtime reload, and a consented real smoke test.

## Protected activation handoff

The scoped deployment workflow publishes the candidate with the patient feature
flag off. The separate `patient-native-auth.yml` workflow requires the protected
production environment, exact main SHA, terminal successful main CI, the same
release header already published on the patient host at `/releasez`, and explicit mode,
confirmation, C-Level actor and authorization reference. Publication must never
be reported as activation.

CI runs the isolated native protocol in a separate disposable job. Only after
the test succeeds does it upload `patient-native-auth-proof-<SHA>`, containing the
run ID, release SHA and SHA-256 digests of the test and migration. The activation
workflow downloads that artifact from the verified successful CI run and checks
every binding before accessing the Management secret. Operator certification
booleans cannot substitute for this proof. Consented smoke approval remains an
explicit receipt-backed human authorization, not a fabricated automatic result.

Activation also requires `deployment_run_id`: a successful exact-SHA run of the
scoped production workflow. Its `patient-native-edge-proof-<SHA>` artifact binds
the manifest digest and all five deployed Function IDs/versions. The activation
workflow validates the originating run and receipt, and the helper compares
those exact versions with the current provider inventory before any write.
An `ACTIVE` Function status alone is insufficient. The manual helper equivalently
requires that receipt as `PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT` JSON.

The workflow's remote transport uses pinned SSH host verification and forwards
the protected Management token only over encrypted stdin to a process running
the certified helper source. The token is absent from SSH arguments, filesystem
payloads, runtime configuration and emitted receipts. The workflow stages the
environment; the explicit app-only same-SHA runtime recreation below is still
required to reload it. A normal redeployment of an active SHA is a no-op.

Failed remote activation emits only a statically enumerated helper error code,
or `patient_native_auth_upstream_http_<status>` for a three-digit HTTP status
from 100 through 599. The entire SSH error output must be exactly one recognized
code, optionally followed by one line ending; warnings, extra lines, unknown
codes, arbitrary text and mixed credentials remain `patient_native_auth_remote_failed`.
A local SSH process timeout emits only `patient_native_auth_remote_timeout`.
The remote loader applies the same allowlist before output, and the runner does
not print raw stderr, failed stdout, URLs, request bodies, tokens or key material.
These diagnostics do not relax inventory, certification, hook-secret equality,
cutover or runtime gates, and do not prove activation or permission to retry.

Auth hook-secret binding accepts only the exact stored secret or the Management
API's lowercase hexadecimal HMAC-SHA256 of that complete secret, keyed by the
fixed project reference. The `v1,whsec_` prefix is part of the HMAC input; no
trimming, prefix removal, digest from another project, masked value, or unknown
representation is accepted. This follows the official Supabase CLI's
[v1 Auth-config read](https://github.com/supabase/cli/blob/fbc6df7fcc88fdd19bb03c95c37f53cc4119199c/pkg/config/updater.go#L135-L145),
[Send SMS digest mapping](https://github.com/supabase/cli/blob/fbc6df7fcc88fdd19bb03c95c37f53cc4119199c/pkg/config/auth.go#L568-L575),
and [project-keyed HMAC implementation](https://github.com/supabase/cli/blob/66ccc6f63a9a26b29c368698994a0843d23b80be/apps/cli/src/commands/config/push/push.secret.ts).

An existing SMS hook or enabled phone Auth requires a matching binding before
any runtime backup/save or external mutation. Absence is allowed only for an
unconfigured hook during initial preparation. Readback must confirm the same
key after hook configuration and before cutover, then again after enabling
phone Auth and before staging the true runtime flag. Missing or mismatched
readback fails closed; both hook URIs and enabled states must also survive the
final phone-Auth readback. A failure after cutover can leave a partial external
state requiring governed reconciliation, not an automatic rollback or retry.
The helper preserves all existing keys and does not log values or digests.
The runtime backup is materialized only at the first authorized save, retaining
the existing exclusive creation, private permissions and atomic replacement.
This compatibility does not prove the current production binding until its
guard succeeds there; Edge secret digests are a separate contract, unchanged.

The canonical runtime is `/opt/evadisparador`, with its protected configuration
at `/opt/evadisparador/production/runtime.env`; the remote workflow deliberately
does not forward a runtime-path override. The pinned SSH user `ederson.junior`
already owns this configuration and its production directory. The certified
helper runs directly as that owner with `node`, without `sudo` or a root login.
The transport does not grant privileges or alter ownership, groups, sudoers,
or access permissions; preserve the private directory and runtime-file modes.
An owner/runtime mismatch is an operational blocker, not authorization to broaden
access. `/readyz` on the patient hostname is
not an allowed patient-host route. `/releasez` proves the exact release header,
not native patient authentication or delivery; the normal CRM/runtime readiness
and authenticated patient smoke remain separate gates.

`eva-clinic-appointment` is included in the five-Function scope so its bundle
contains the current shared native-session proof gate. The patient BFF permits
only `request_id` and `action: recheck|commit`; the Function still authorizes the
request through the caller-scoped `eva_clinic_authorized_request` before provider
work and retains its existing effect gate. No other Function operations expand.

For the equivalent manual fallback, an explicitly authorized operator runs
`node scripts/patient-native-auth-activation.mjs` from the certified release on
the runtime host. Supply `SUPABASE_ACCESS_TOKEN` through a protected secret
environment injection for that process only, such as the deployment environment's
secret-backed SSH stdin channel or an approved secret manager. Do not retrieve
the token into chat, add it to the command line, enable shell tracing, copy it
into `runtime.env`, or store it in logs or release artifacts. If the protected
runner cannot supply that channel, activation remains blocked; do not invent a
credential or reuse an unrelated secret. The runtime host must already hold its
project-matched service-role key in the protected runtime file.

Required non-secret inputs are `RELEASE_SHA`, `PATIENT_NATIVE_AUTH_ACTOR_ID`
(canonical C-Level owner), `PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE`, and
`PATIENT_NATIVE_AUTH_CERTIFICATION`. Certification JSON must match the exact SHA,
successful CI, migration `20261004045830`, the five functions in the native edge
release manifest, verified native protocol and approved consented smoke. These
fields are operator attestations backed by retained receipts, not self-proving
evidence and must never be populated optimistically.

Use `PATIENT_NATIVE_AUTH_MODE=prepare` with
`PATIENT_NATIVE_AUTH_CONFIRMATION=PREPARE_PATIENT_NATIVE_AUTH` to persist
recoverable runtime keys and configure/read back hooks without enabling patient
login. Only after reviewing the prepared receipt use mode `enable` with
confirmation `ENABLE_PATIENT_NATIVE_AUTH`. The helper records the governed
cutover before enabling phone Auth and staging the runtime flag. It never changes
the dedicated sender, sends an OTP, or reloads the application.

Finally use the protected `deploy-production.yml` workflow with the same full
SHA still at `origin/main`, terminal successful main CI, `deploy_application=true`,
`runtime_recreate=true`, `edge_manifest=pr156_full` (no Functions are deployed),
and `runtime_recreate_confirmation=RECREATE_EVA_RUNTIME_SAME_SHA`. Supply
`runtime_recreate_spec` containing only non-secret `actorUserId`,
`authorizationReference`, and `reason` from the explicit owner authorization.
All other boolean inputs, including migrations, preview, Function publication,
configuration mutation, secret rotation, and other activations, must be false.
This mode only reloads already-staged environment; it does not stage or enable it.

The workflow generates `r<run-id>-<attempt>` and passes a validated scope packet
over pinned SSH to the immutable release script. Under the deployment lock the
script rechecks the already-active SHA, existing image and current container
labels, proxy target and health. It never builds an image in recreation mode.
New web/scheduler names include that generation while retaining the release SHA
labels. Any name collision fails without removing an existing container. The
old pair stays until the new health checks and proxy cutover; failures retain
the existing forward-only reconciliation behavior. The non-secret authorization
receipt is retained with mode 0600 under `production/releases/history`.

For CLI orchestration, `production-runtime-recreate.mjs prepare` validates the
same input names and Actions run identity and emits only the three transport
variables `EVA_RUNTIME_RECREATE`, `EVA_RUNTIME_GENERATION`, and
`EVA_RUNTIME_RECREATE_PACKET`. The immutable deploy script independently
validates that packet. It is not an alternate authorization or CI bypass: use
the protected workflow, not ad-hoc generated IDs or a direct host invocation.

A container restart alone does not reload an environment file. Verify release
headers, patient BFF bootstrap, consented native
OTP delivery and login, PIN lock/unlock, logout, direct API rejection, and an
unaffected staff login. Until those receipts exist, `runtimeActivationProven`
and `realDeliveryProven` remain false.
