# Quality debt register

## `no-explicit-any` migration

The first baseline found 267 explicit `any` occurrences across application
screens and Edge Function provider boundaries. Treating that pre-existing count
as an error would prevent a security release from reaching CI without making it
safer, so the rule is a warning temporarily.

The exception is not a waiver for new code: request boundaries must use Zod,
external provider payloads must enter as `unknown`, and browser DTOs must list
their fields explicitly. Remove the legacy occurrences in small, test-backed
areas in this order:

1. Edge Function provider responses and webhook payloads.
2. Device, agent, simulator and clinic screen DTOs.
3. Reports, CRM and low-risk visual components.

Before changing the rule back to an error, CI must show zero `any` warnings and
the relevant unit/integration tests must cover the converted boundary.

## Spreadsheet dependency provenance

`xlsx` is pinned to the vendor's 0.20.3 tarball because the required release is
not distributed through the npm registry. `pnpm-lock.yaml` records its
SHA-512 integrity hash; do not change either the URL or the hash without a
documented vendor release review. The release gate runs `pnpm audit --prod`,
but that advisory feed cannot fully cover this direct tarball, so each version
change also requires a manual CVE/release-note check and a regenerated lockfile.
