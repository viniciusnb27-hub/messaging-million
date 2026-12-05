# Destination guard CI reconciliation

- Task: `MOBIMEDICAL_CI_GUARD_20260905`.
- Base: `73366dd3d4245e722e07f45868bd897fd9609eab`.
- Capsule hash: `17971805e29159e52bd89d66f46268bc51b0eb5ec82d36705dc72a798f4abef5` (SHA-256 of compact parsed JSON excluding `capsule_hash`, original key order).
- Authority: AGENTS SHA-256 `b657ded38aa8137571c7526e0ad51fb251fca0649be81e47a3ca4aa07a72212d`; capsule, authority and current base validated locally in LAB.
- Failure evidence: [CI 33976622951](https://github.com/yattatecnologia-stack/eva-disparador/actions/runs/33976622951), coverage: 1 failed / 1231 passed; financial-under5 passed. Subsequent quality steps did not execute.
- Cause: the source assertion still expected two direct destination RPCs in the handler after they moved into the atomic reservation function. No runtime change is needed for this failure.
- Change: follow atomic RPC, error and denial handling before send; additionally verify SQL reservation, revalidation and authorization ordering, denial exception/return, and service-only grants. No tests removed or skipped, no thresholds lowered.
- Independent review: Terra inspected handler, SQL and behavioral tests read-only; agreed with this bounded correction. This is not a comprehensive security sign-off.
- Validation: superior Business OS gate passed before editing; affected Vitest suites passed (2 files, 14 tests); affected Prettier and `git diff --check` passed.
- SQL execution: this test-only change reuses the prior isolated PostgreSQL receipt for unchanged SQL. Source assertions alone do not prove database behavior.
- Ownership: root only writer. `.artifacts/` preserved and excluded. No runtime, workflow, migration, production or provider changes.
- Ready state: `LOCAL_TEST_RECONCILED_NOT_PRODUCTION`. Next: commit and certify the new exact SHA remotely once. Earlier successful checks are not certification of the new SHA.
- Remaining production gates are unchanged in `MOBIMEDICAL-REMOTE-CONTINUATION-20260905.md`: verified business inputs, behavioral/schema/role proofs, canonical provider integration and governed promotion. Campaigns remain paused.

Elapsed local correction: approximately 5 minutes. Progress is still 3 of 4 preparation/certification milestones (75%), not 75% of platform readiness. Full CI success is the fourth milestone; it is not production approval.
