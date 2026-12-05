# EVA operational candidate — exact publication reconciliation

State: `PREPARING_IMMUTABLE_CANDIDATE_NOT_DEPLOYED`.

## Authority and observed baseline

The user requested continued progress until EVA is ready to sell. Task Capsule version 7 (`251f26331e0b337688fec8816d5266b2274bf114df9755348787bbe68df7ddef`) covers the local candidate and read-only release reconciliation. It does not certify production or permit unbounded provider effects. Campaigns, bulk replay, Salvy purchases and real charges remain separately controlled.

Observed on 2026-09-12 at approximately 17:53 UTC:

- Remote `main`: `718ff737bf2a838b5a712b7e388119a394e00bcc`.
- Public `/readyz`: HTTP 200, configuration and Supabase checks OK, `X-EVA-Release` equal to that base SHA and `Cache-Control: no-store`.
- Supabase project `cuzhggjtfamlhdvbzafj` (Yatta Tecnologia) active and healthy.
- Remote `uazapi-webhook`: version 174, active, `verify_jwt=false`, bundle digest `6f69c5e41e8972c3a65c430b1a7138c2d5c5725ae1ba7da196cbd7f48f5b26fe`.
- All ten downloaded webhook bundle files compare byte-for-byte equal to the base Git source, including all nine shared imports. No remote-only code was found in this scope.
- Exact new table `private.eva_whatsapp_provider_receipts` and RPCs `public.eva_whatsapp_receipt_record(uuid,text,text)` and `public.eva_blast_receipts_read(uuid,uuid[])` are absent remotely.

## Exact candidate publication scope

| Component     | Candidate delta                                                              | Gate                                                                                                                            |
| ------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| Database      | Only `20260912164008_eva_campaign_provider_receipts.sql`                     | Additive private receipt table, two RPCs and two indexes; verify schema, grants and narrow application decision before mutation |
| Edge          | Only `uazapi-webhook`, plus its new `_shared/campaign-receipt.ts` dependency | Preserve existing manual device authentication and `verify_jwt=false`; no other Function publication or pruning                 |
| Web/scheduler | Same immutable candidate image, in a forward-only release                    | Exact main SHA, mandatory quality/Lab/compatibility, production-configured build and matching release labels                    |

The frontend includes receipt display and the bounded baseline type corrections recorded in the validation receipt. `process-message`, agent-message worker, billing, clinic, Salvy, Aiqfome and LLM Functions are not part of this publication delta.

Remote migration history includes earlier fixes under server-generated prefixes (for example `claim_specific_agent_message_job` at `20260909200108` and backpressure/archive fixes under September 11 timestamps). The cumulative Git inventory is not an application manifest. Do not replay earlier migrations merely because their local prefixes differ. No migration history repair or global `db push` is authorized by this document.

## Evidence and pending gates

The previous Linux build proves the fingerprinted source with fake configuration and basic `/healthz`; it is not a production-configured image and does not prove scheduler parity or authenticated routes. Full test and SQL receipts are in `eva-operational-validation-receipt-20260912.md` and its linked evidence.

The three latest GitHub runs inspected in this turn remain `startup_failure`: `34621573276`, `34621349469`, `34621285334`. The latest run has zero jobs. Its authenticated GitHub run page explicitly reports account payment failure or a spending limit requiring an increase. This is a confirmed billing/spending gate, not a source compilation failure. No account billing or limit was changed, and no repeated run was triggered. No current successful CI certificate exists; do not weaken checks or represent local evidence as a passed GitHub run.

Before freezing the candidate, all 499 source paths from the remote-build archive were fingerprinted again against the current working tree. The result remains `dca01be4e6ad4bc38bf5e19c8d62d4b1d9e24d073dbbc9e7ef19228fdbd5f0cc`, exactly matching the successful Linux build. Only documentation/certification metadata changed during this follow-up.

Remaining before a production-ready claim: immutable candidate binding, required quality/Lab/compatibility, reconciliation of documented baseline advisor warnings, exact publication approval and execution, matching web/scheduler SHA, authenticated commercial and clinical route checks, and consented inbound → offer → checkout → payment confirmation → access evidence. A successful health endpoint alone closes none of the business-effect gates.

Current AGENTS.md mandates forward-fix only. Historical rollback directions in the older production runbook are superseded and must not be executed.
