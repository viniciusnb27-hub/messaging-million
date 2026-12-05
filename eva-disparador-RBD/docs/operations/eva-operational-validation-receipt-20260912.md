# EVA campaign receipts — operational validation receipt

State: `LINUX_BUILD_VERIFIED_NOT_DEPLOYED`.

## Identity and scope

- Task: `EVA_OPERATIONAL_RECEIPTS_20260912`.
- Base: `718ff737bf2a838b5a712b7e388119a394e00bcc`.
- Branch: `codex/eva-operational-acceleration-20260912`.
- Capsule version 6: `f5c9b87869b85a5ef1b9e7cd4a89634b00ae91a09f54a36774be5693b1d626e3`; adds explicitly approved isolated remote Linux build only. Earlier local test receipts retain their version-5 provenance.
- Candidate commit: not created yet; working-tree results are not an immutable release certificate.
- Production destination remains the approved objective. This receipt authorizes no deployment, campaign start, replay, purchase, payment, or provider activation.

The implementation records authenticated UAZAPI delivery/read observations privately and reads them through exact device/message joins in the existing campaign detail page. It does not change campaign status, contact outcome, leases, historical attempts, or dispatch authority. Read evidence does not invent a delivery timestamp. Duplicate contacts are counted by distinct current messages; historical attempts do not certify a newer contact message.

## Completed checks

| Check                        | Observed result                                                                | Boundary                                                          |
| ---------------------------- | ------------------------------------------------------------------------------ | ----------------------------------------------------------------- |
| Proposal validation          | Valid, hash `577797ebd6e39c7e1bd687784a2df51980c9b6844efed17ef8dacca001402078` | Planning input, not production permission                         |
| Superior Eden integrity gate | PASS after formatting normalization                                            | Local checkout                                                    |
| Node runtime                 | Real Node `22.23.2`, runtime gate PASS                                         | Temporary native runtime; no global configuration change          |
| TypeScript app and worker    | PASS                                                                           | Local source                                                      |
| Receipt SQL pgTAP            | 37 tests PASS with rollback                                                    | Isolated schema copy; synthetic data only                         |
| Concurrent receipt writes    | PASS, one row with both observations; duplicates preserve timestamps           | Two independent PostgreSQL sessions; fixtures cleaned             |
| Security Advisor             | Zero receipt-object findings; four pre-existing unrelated warnings             | Official CLI, isolated database                                   |
| Focused final regression     | 53 tests PASS across seven files                                               | Receipt parser/UI, ownership/reset mocks, exact package contracts |
| Browser regression           | 38 tests PASS on desktop/mobile Chromium                                       | Synthetic authentication and loopback-only Supabase               |
| Cumulative migration package | Static preflight PASS, 159 prefixes, 50 unchanged Functions                    | Inventory only; never a bulk execution manifest                   |

Full coverage completed on Node 22 with two workers: **334 files and 1,735 tests PASS**, zero failed or skipped tests, in 387.62 seconds. Aggregate coverage is 58.62% statements, 58.07% branches, 65% functions, and 60.53% lines; passing tests is not a claim of complete source coverage. Earlier runs failed on ten stale mock cases, six timeouts, and then two historical package contracts; those causes were corrected or reconciled before this final successful run.

All **96 Function entry points passed Deno check**. Full ESLint completed with zero errors after the parser correction; pre-existing warnings are not represented as zero warnings.

Final repository-wide formatting and the required quality-format check passed. A read-only GitHub check on 2026-09-12 found the three latest repository runs (34621573276, 34621349469, 34621285334, from 2026-09-11) ended in `startup_failure`. That is not evidence of a successful alternative Linux builder; the current billing cause was not established and no new remote run was dispatched.

## Findings corrected during validation

- The webhook rejects receipt batches above 128 observations with HTTP 413 before any RPC. It never silently confirms a truncated batch. Recovery of larger provider batches is not proven and remains an explicit operational limit.
- UI reads invalidate old campaign/contact generations, permit only one in-flight RPC, and queue at most one read of the latest target. Loading, unavailable, and valid absence have distinct states. Empty/error campaign transitions clear previous totals.
- Baseline ownership tests now model the existing product assignment guard; a mismatched product remains blocked before provider dispatch. The reset test permits the reply queue only in its intended positive fixture. Runtime guards were not relaxed.
- Historical migration-package domains were preserved exactly; additional inventory uses dated domains. Exact historical release assertions remain unchanged.
- Provider ID control characters are rejected without a lint-suppressed control-character regular expression.

## Open certification gates

- Linux build gate resolved by the separately authorized isolated remote build: Linux/amd64 bundle produced and runtime `/healthz` returned 200 without external networking or published ports. The two earlier local Docker failures remain historical evidence, not the current gate state. This is a fingerprinted working-tree build with fake configuration, not a production-configured image or immutable release certificate.
- Immutable candidate SHA, compatibility/release-readiness evidence, and exact migration/Function publication scope.
- Controlled real inbound receipt and sale/payment/clinical-access proof remain distinct from these synthetic tests. Campaigns remain paused until explicitly started.

## Evidence

- `eva-operational-concurrency-receipts-20260912.md`.
- `eva-operational-advisors-20260912.md`.
- `eva-operational-package-reconciliation-20260912.md`.
- `eva-operational-deno-certification-20260912.md`.
- `eva-operational-linux-build-20260912.md`.
- `eva-operational-remote-linux-build-20260912.md`.
- `supabase/tests/database/eva_campaign_provider_receipts.test.sql`.

Next action: finish certification on a frozen candidate, then reconcile the exact production publication scope without starting campaigns or broadly replaying old work.
