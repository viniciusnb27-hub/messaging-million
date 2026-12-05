# Linux build runtime receipt — 2026-09-12

- Target: `build` from `Dockerfile`
- Tag: `eva-operational-acceleration:local-dirty-20260912`
- Inputs: loopback Supabase URL, synthetic publishable key, `local-dirty` SHA labels
- Base: `oven/bun:1.3.14` (cached)
- Result: blocked; no image produced
- Evidence: dependencies cache hit; `COPY . .` completed; `bun run build:linux` reached Vite `transforming...` and produced no further output for approximately 180 seconds. Client process was then interrupted.
- Docker: Server 29.7.2, 8 CPUs, approximately 3.83 GiB VM memory
- No OOM evidence was observed; no claim is made about root cause.
- No runtime stage, provider, suite, or external effect was executed.
