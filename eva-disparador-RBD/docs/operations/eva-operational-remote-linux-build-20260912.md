# EVA isolated remote Linux build — 2026-09-12

State: `LINUX_BUILD_VERIFIED_NOT_DEPLOYED`.

The user explicitly approved using the Eden/LLM VPS for an isolated build, without changing existing services, deploying EVA, activating models, or invoking providers. The saved Termius forwarding entry was activated and the existing `eva-llm-via-eva` alias used. No credentials or SSH configuration were changed.

## Provenance

- Base Git SHA: `718ff737bf2a838b5a712b7e388119a394e00bcc`; candidate commit not created.
- Capsule version 6 hash: `f5c9b87869b85a5ef1b9e7cd4a89634b00ae91a09f54a36774be5693b1d626e3`.
- Allowlisted source snapshot: 499 regular files from application/public/shared code and explicit build configuration, lockfiles and scheduler; no `.env`, credentials, `.git`, dependencies or real data.
- Source fingerprint (sorted path, NUL, content, NUL): `dca01be4e6ad4bc38bf5e19c8d62d4b1d9e24d073dbbc9e7ef19228fdbd5f0cc`.
- Transferred source archive SHA-256 verified remotely: `9640a2bd77653fac4b07450a61563387c2bbddcc19aaefb355369313547db6f4`.
- Bundle SHA-256 verified after download: `79889b75e69e00530913d83fc97440fea234c932a8cfc4234e341d78f5a0b75f`.

## Execution and result

Official `oven/bun:1.3.14` resolved to digest `sha256:e10577f0db68676a7024391c6e5cb4b879ebd17188ab750cf10024a6d700e5c4` and Linux/amd64. `bun install --frozen-lockfile` installed 815 packages in 8.07 seconds. The isolated builder then passed `bun run build:linux`; Vite phases reported 4,313 / 116 / 2,481 modules, and `.output/server/index.mjs` exists.

Build containers ran as UID 1001, capped at 2 CPUs and 6 GiB, with read-only root, bounded temporary storage, dropped capabilities and no-new-privileges. Only the dependency install used bridge networking. Compilation used no networking, no published ports, fake loopback Supabase configuration, release SHA `unknown` and UI release mode `off`.

Runtime smoke used official `node:22.22.1-alpine`, digest `sha256:8094c002d08262dba12645a3b4a15cd6cd627d30bc782f53229a2ec13ee22a00`, with no networking, no published ports, read-only source, 512 MiB and one CPU. The server started on internal loopback and returned:

```json
{
  "platform": "linux",
  "arch": "x64",
  "node": "v22.22.1",
  "health_status": 200,
  "cache_control": "no-store",
  "external_network": false,
  "published_ports": 0
}
```

The server was terminated after the smoke and task containers used automatic removal. Final inspection showed only the same three pre-existing running containers: `77415ea34d61` (`eva-megadata-readonly`), `5330a37a62cc` (`eva-llm-node-ollama-1`, healthy), and `59eaa3191cce` (`eva-llm-preload`), all still up six days. No existing container was restarted or stopped.

## Retained artifacts and limits

- Remote exclusive directory: `/tmp/eva-receipts-build-20260912.zdFAcR`, approximately 621 MiB including build dependencies and logs; retained for audit, no pruning.
- Local bundle and build log: `/private/tmp/eva-linux-certification-20260912.bz7UlQ/`; transfer completed successfully.
- Bundle: `eva-linux-amd64-bundle.tar.gz`, containing `.output` and `scripts/eva-scheduler.mjs`.
- Downloaded official base images remain cached; the saved access tunnel remains active.

This verifies compilation and basic process health of the fingerprinted snapshot. It does not certify a full production Docker image, `/readyz`, production configuration, immutable candidate SHA, deployed migrations/Functions, authenticated routes, sale/payment/access or real provider receipts. No deployment or production activation occurred. Earlier failed local builds remain documented in `eva-operational-linux-build-20260912.md`. No application source changed during this remote-build step; earlier functional tests were not needlessly rerun.
