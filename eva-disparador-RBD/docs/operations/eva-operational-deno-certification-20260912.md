# EVA Operational — Deno static certification (2026-09-12)

## Scope

- Candidate base SHA: `718ff737bf2a838b5a712b7e388119a394e00bcc`
- Task capsule: `EVA_OPERATIONAL_RECEIPTS_20260912`, v5 (reconciled by the integrator; the lane initially reported superseded v4 metadata)
- Capsule hash: `ec4f8fa5e9663746302a37a9bb29b41f111def6f5fe9c44856c318852a9220cf`
- Target set: every `supabase/functions/*/index.ts` discovered by `rg --files`
- Target count: 96

## Method

Static type checking only. Each target was checked once with a maximum concurrency of two:

```text
/private/tmp/eva-joint-deno.lkxn3m/deno check --no-lock <function>/index.ts
```

Runtime: Deno `2.9.5` (TypeScript `6.0.3`). No function was started, no provider was contacted, and no deployment or source/runtime change was made by this certification.

## Result

| Check                     | Result |
| ------------------------- | ------ |
| Targets discovered        | 96     |
| Passed                    | 96     |
| Failed                    | 0      |
| Shared toolchain failures | 0      |

## State

`LOCAL_STATIC_CERTIFIED_NOT_DEPLOYED`

This is static Deno evidence only. It does not authorize production, external effects, database migration, provider activation, or replace the remaining release gates.
