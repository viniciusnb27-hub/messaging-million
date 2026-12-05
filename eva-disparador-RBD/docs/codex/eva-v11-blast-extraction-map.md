# EVA V11 — Blast Processor Extraction Map

Source authority remains `supabase/functions/blast-processor/index.ts` until canary parity is proven.

## Already extracted into worker-safe modules

| Existing block               | V11 destination                                                             | Status           |
| ---------------------------- | --------------------------------------------------------------------------- | ---------------- |
| `failureFrom`                | `workers/eva-queue/src/provider-adapter.ts::normalizeWorkerProviderFailure` | precompiled      |
| `backoffSeconds`             | `workers/eva-queue/src/blast-domain.ts::blastBackoffSeconds`                | precompiled      |
| `renderMessage`              | `workers/eva-queue/src/blast-domain.ts::renderBlastMessage`                 | precompiled      |
| `pickWeightedDevice`         | `workers/eva-queue/src/blast-domain.ts::pickWeightedBlastDevice`            | precompiled      |
| Evolution/UAZAPI send/health | reuse `supabase/functions/_shared/whatsappProvider.ts` from Bun             | precompiled seam |

## Queue lane work remaining

### 1. Device repository / allocator

Port behavior, not code duplication:

- `loadPool`
- `recordHealth`
- `device_daily_usage`
- `get_device_credentials_for_service`
- `increment_device_usage`

Target: one allocator authority with atomic capacity reservation. Do not retain random choice plus non-atomic usage increments as final multi-worker concurrency control.

### 2. Suppression repository

Port `isContactSuppressed` using existing authorities:

- `crm_lead_identities`
- `crm_contact_suppressions`
- destination hash
- blacklist compatibility

Re-check immediately before external send.

### 3. Contact business state

PGMQ transports only `blast_contacts.id`.
Worker reloads contact/campaign and verifies:

- tenant matches queue job
- campaign `running`
- contact expected queued/claimed state
- external effects allowed
- not suppressed
- idempotency/provider message not already accepted

### 4. Provider execution

Use shared `sendText` directly from Bun.
On provider-confirmed success:

1. persist delivery attempt
2. persist/reuse conversation
3. persist outbound message
4. update device usage/health
5. mark `blast_contacts` sent
6. ACK PGMQ only after durable business completion

### 5. Post-send persistence failure

Preserve existing invariant:
provider confirmed + internal persistence failure MUST NOT trigger blind resend.
Persist `sent`/accepted state with sync warning and reconcile internal state.

### 6. Unknown delivery

Preserve existing invariant:
timeout/502/503/504/unconfirmed -> `delivery_unknown` -> `eva_reconcile`.
ACK the original outbound queue item after the unknown state is durably recorded.
No automatic resend until provider lookup proves unsent.

### 7. Retryable rejected failure

Rate limit/transient rejection -> queue VT/backoff with jitter; do not create a new logical duplicate job.
Permanent validation/auth/licensing -> durable error + ACK.

## Legacy compatibility

During canary:

- `blast-processor` remains available.
- Campaign planner chooses legacy vs PGMQ by feature flag/canary allocation.
- Do not delete `claim_blast_contacts`, leases or cron path until parity evidence exists.

## Critical difference from current implementation

The current Edge path claims one contact and performs the entire provider effect in a request. V11 separates:

```text
blast_contacts full backlog
        ↓
planner / execution horizon
        ↓
PGMQ ref-only job
        ↓
persistent worker
        ↓
allocator + provider + durable state
```

This extraction map is authoritative for Q1 unless production recheck shows a newer provider path.
