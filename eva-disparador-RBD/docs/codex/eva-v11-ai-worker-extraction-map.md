# EVA V11 — AI Worker Extraction Map

Current authority: `supabase/functions/process-message-worker/index.ts` + `supabase/functions/process-message/index.ts`.

## Observation

The current worker already has the right durable business ledger: `agent_message_jobs`.
It claims jobs, validates incoming message/conversation/agent/device/history, then invokes `process-message` with `x-eva-job-id` and an empty body.

This gives V11 a fast migration path without rewriting AI behavior first.

## Canary-compatible V11 path

```text
agent_message_jobs
      ↓
PGMQ eva_ai carries agent_message_jobs.id
      ↓
persistent Bun AI worker
      ↓
reload authoritative job + tenant
      ↓
compat call process-message with x-eva-job-id
      ↓
process-message keeps current domain behavior
      ↓
mark business job succeeded/failed
      ↓
ACK/retry PGMQ
```

This Edge compatibility call is temporary but acceptable for the first queue canary because it removes scheduler/claim pressure immediately while preserving the existing AI domain implementation.

## Phase 1 — minimum implementation

1. Producer creates/locates `agent_message_jobs` exactly once using existing `incoming_message_id` uniqueness.
2. Enqueue `agent_message_jobs.id` in `eva_ai`; no prompt/history/content in PGMQ.
3. AI worker reloads `agent_message_jobs` and verifies `empresa_id` indirectly through conversation/agent/device authoritative state until the ledger itself has an explicit tenant column if needed.
4. If job already `succeeded`, ACK queue idempotently.
5. If permanent missing message/conversation/agent/device, persist current safe error and ACK/DLQ according to policy.
6. Call current `process-message` using `x-eva-job-id`.
7. HTTP/network transient failure -> queue retry/backoff; preserve current error taxonomy.
8. Successful `process-message` -> mark business job succeeded, then ACK PGMQ.

## Phase 2 — direct domain extraction

Only after queue canary is stable:

- extract process-message domain services into runtime-neutral modules;
- call them directly from Bun;
- retain Edge `process-message` as HTTP compatibility facade importing the same services;
- remove one HTTP hop without changing business behavior.

## Reuse instead of rewrite

Existing helpers remain authoritative during Phase 1:

- `_shared/inbound-worker-utils.ts`
  - `buildAgentMessageJobFailure`
  - `computeAgentMessageRetryDelayMs`
- current `process-message` tool/prompt/policy behavior
- current conversation/message persistence

## Do not carry forward

- Edge worker claim loop as permanent consumer;
- `limit <= 25` HTTP cron worker as scale mechanism;
- duplicated history load in both compatibility worker and process-message if process-message already reloads it by job id.

## Safety

- inbound/AI capacity is reserved ahead of blast lanes;
- no AI queue payload contains PII or message content;
- no ACK before business state is durable;
- feature flag/canary controls producer routing;
- current Edge worker stays available for rollback until parity is proven.
