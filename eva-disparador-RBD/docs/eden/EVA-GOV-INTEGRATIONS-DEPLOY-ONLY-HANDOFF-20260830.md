# EVA Government Integrations — deploy-only handoff

Status: `CODE_READY_EXTERNAL_GATES_PENDING`. This package may be reviewed and published, but no deploy, migration, timer or provider call is authorized by this document.

## Release scope

- Web: factual government inventory in `/integracoes`.
- Edge: `integration-readiness` returns tenant-scoped, redacted public-data receipts.
- Edge: `eva-public-data` persists normalized cache only after provenance succeeds.
- Existing Supabase foundation: `20260822090000_eva_trusted_public_data_private_foundation.sql` must already be reconciled/applied before both Edge Functions.
- External Cofre: RFB schema, pinned writer contract, runner, environment template and hardened systemd templates.
- Security: criminal-certificate contract only; no PF credential, queue, call or storage is enabled.

## Required deployment order

1. Confirm candidate SHA equals reviewed SHA and `origin/main` has not moved.
2. Run focused tests, typecheck, format/secret gates and the canonical EVA check.
3. Reconcile the existing Trusted Public Data migration by content/hash; never reapply by filename alone.
4. Deploy `eva-public-data` and `integration-readiness` from the same candidate SHA.
5. Deploy web from that same SHA.
6. Verify `/readyz` and `x-eva-release` match the candidate SHA.
7. Perform an authenticated, same-tenant smoke of `/integracoes`; verify an unauthorized tenant is denied.
8. Execute one approved synthetic public-data lookup and confirm the UI shows only redacted receipt time/freshness, never the payload.
9. Keep RFB timer disabled. Install/enable it only after the Cofre writer path, digest, schema preflight and owner GO are recorded.
10. Keep criminal background `prepared_not_authorized` until Conecta eligibility, legal basis, retention and identity-vault gates are approved.

## Stop conditions

- SHA drift between web, Edge or `/readyz`;
- missing/private foundation migration divergence;
- cross-tenant result, raw payload, subject hash, secret or PII in readiness response;
- CNPJ primary authority different from `YATTA_COFRE_CNPJ`;
- RFB writer missing, unsigned, digest mismatch, non-UUID run, invalid receipt or unavailable advisory lock;
- any attempt to infer criminal conviction or reject automatically;
- timer/provider/external effect enabled without a separate owner GO.

## External material still required

The one non-code dependency is the canonical Cofre writer/table mapping. This repository cannot safely manufacture that mapping because it would risk creating a second CNPJ authority. Supply the current Cofre loader repository or a signed writer conforming to `WRITER-CONTRACT.md`; after that, the runner preflight is the final activation gate.
