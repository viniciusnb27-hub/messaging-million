# Testes E2E (Playwright): como e quando rodar

## Quando rodam sozinhos

- **Todo PR com perfil `full`** (qualquer mudança fora da tela de login do paciente): o job
  `quality_core` do `ci.yml` roda a suíte E2E inteira (`tests/e2e`, desktop e mobile).
- **PR que só mexe na tela de login do paciente** (`src/pages/Login.tsx`,
  `tests/e2e/eva-brand.spec.ts`, `tests/unit/patient-first-access-login-contract.test.ts`):
  o job `patient-fast` roda só `tests/e2e/eva-brand.spec.ts` no projeto `desktop-chromium`.
- Push na `main` e `workflow_dispatch` sempre usam o perfil `full`.

## Por que só pelo wrapper

O E2E nunca pode falar com a internet nem com um Supabase real. Por isso:

- `bun run test:e2e` (`scripts/run-e2e-isolated.mjs`) cria um _network namespace_ Linux
  (`unshare --net`) com firewall `iptables`/`ip6tables` que bloqueia tudo, exceto o loopback
  para a porta do app (padrão `3101`) e o Supabase falso em `127.0.0.1:54331`.
- Dentro do namespace ele faz o build, sobe o app e roda `pnpm exec playwright test`.
- O `playwright.config.ts` recusa rodar fora do wrapper (`E2E_NETWORK_NAMESPACE_REQUIRED`).
  Não chame `playwright test` direto.

## Como rodar na sua máquina

Precisa de **Linux** (ou WSL2/VM/container Linux) com `unshare`, `iproute2`, `iptables`,
`ip6tables`, permissão de root para criar o namespace, `bun` e `pnpm`. No Windows/macOS
nativo o wrapper sai com código 126.

```bash
bun install --frozen-lockfile
bunx playwright install --with-deps chromium
# suíte inteira
sudo -E env "PATH=$PATH" "HOME=$HOME" pnpm_config_verify_deps_before_run=false bun run test:e2e
# um arquivo e um projeto
sudo -E env "PATH=$PATH" "HOME=$HOME" pnpm_config_verify_deps_before_run=false bun run test:e2e tests/e2e/eva-brand.spec.ts --project=desktop-chromium
```

`pnpm_config_verify_deps_before_run=false` evita que o `pnpm exec` tente reinstalar as
dependências (instaladas pelo bun) sem rede dentro do namespace.
