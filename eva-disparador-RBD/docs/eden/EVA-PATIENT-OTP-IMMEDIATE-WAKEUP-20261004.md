# Patient self-registration OTP — immediate wakeup

## Scope and reason

Self-registration persists a challenge before returning its neutral HTTP 202 envelope. Previously only the shared scheduler woke the transactional OTP worker: that job has a minimum 60-second interval and runs after other jobs in a serial loop. The integrator's read-only sample of four first-generation challenges found 38.26 seconds average from creation to OTP issue (55.40 seconds maximum), versus 2.91 seconds average from issue to recorded delivery. These are a small historical sample, not a delivery SLA.

The native Supabase Auth Send SMS hook already sends directly through its reserved outbox, with zero presence delay. This patch does not change that hook, its timeout, the provider, the scheduler, SQL, existing limits or delivery flags.

## Persist first, wake second

After the request RPC accepts a newly generated challenge ID or an explicitly accepted resend, start registers one bounded `EdgeRuntime.waitUntil` invocation of the existing worker. Reused initial challenges do not cause repeated wakeups. The public response remains HTTP 202 with only the signed opaque challenge; it does not wait for provider delivery or disclose account eligibility, queue state, credentials, phone, CPF or OTP.

The internal call has a fixed Function destination, existing server-only service-role authentication, a 30-second request bound and exactly `purpose: PATIENT_SELF_REGISTRATION` plus `challenge_id`. If background registration is unavailable or throws, no untracked invocation starts and the accepted token remains intact. Network errors do not remove or rewrite the persisted challenge.

The worker's targeted mode validates the bounded two-field payload after internal authorization. It never executes the legacy first-access/password-recovery branches and never delivers another challenge from the candidate batch. An empty scheduler payload retains the existing bulk behavior.

## Durability and duplicate prevention

The existing persisted RPCs remain authoritative: eligibility/route checks, row locks and issuance state, generation-bound idempotency key, outbox claim, conditional `pending → sending` reservation, provider receipt, and delivery reconciliation. Parallel wakeups and scheduler polls must win those same reservations. An ambiguous provider result remains `delivery_unknown`; this change introduces no automatic resend after a provider attempt.

The existing candidates RPC returns at most the oldest 50 eligible rows. Targeted wakeups inspect that bounded batch and process at most the exact matching challenge. **A target outside those 50 remains queued for the scheduler; near-immediate processing is not guaranteed under backlog.** Background execution also remains subject to platform lifetime/resource limits. The durable queue and periodic scheduler are therefore retained as fallback, not replaced by an in-memory promise.

Supabase documents this background lifecycle and its hard limits in [Background Tasks](https://supabase.com/docs/guides/functions/background-tasks) and [Function limits](https://supabase.com/docs/guides/functions/limits).

## Local verification and publication boundary

Focused tests cover nonblocking 202, accepted/rejected/replayed requests, failure to register background work, network failure, strict target payloads, target outside the bounded batch, no unrelated/legacy delivery, and duplicate races against synthetic implementations of the existing issuance lock and outbox CAS contracts. They use synthetic identities and mocked database/provider calls; they do not send messages or prove live delivery latency. Existing worker recovery/reconciliation tests remain required.

The `patient_otp_immediate_20261004` production selector allows exactly two Functions: `eva-patient-first-access-otp-worker`, then `eva-patient-self-registration-start`. The existing deployer sorts names and awaits each deployment; worker failure must prevent start deployment. The workflow requires the exact current main SHA and terminal successful main CI before deployment. It rejects application/scheduler releases, migrations/previews, runtime recreation/configuration, secret rotation and every unrelated activation flag for this scope.

Public publication requires the owner's separate authorization, reviewed immutable main/CI, before/after Function inventory with the existing JWT/application guards, and an explicitly authorized real journey to measure the improvement. No migration, provider/secret configuration, paid plan change, or automatic test OTP is part of this patch.
