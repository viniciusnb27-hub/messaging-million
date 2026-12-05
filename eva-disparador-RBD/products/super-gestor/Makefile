.PHONY: bootstrap codex-go dev verify demo db-reset pilot

bootstrap:
	corepack enable
	corepack prepare pnpm@11.8.0 --activate
	pnpm install --no-frozen-lockfile
	cp -n .env.example .env.local || true

codex-go:
	bash scripts/codex-go.sh

pilot: codex-go
	pnpm dev

dev:
	pnpm dev

verify:
	pnpm verify

demo:
	pnpm demo

db-reset:
	pnpm db:reset
	pnpm db:types
	pnpm db:test
