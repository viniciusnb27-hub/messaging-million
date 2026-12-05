# Auditoria estática de CI e release — Cruzeiro Life

## Escopo e limite

Foram lidos somente `.github/workflows/ci.yml` e scripts versionados de
validação e empacotamento. Nenhum workflow foi disparado e nenhum release,
VPS, EVA, provider, Supabase ou ambiente remoto foi acessado.

## CI atual

| Controle         | Evidência estática                                                                                                                          | Estado |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------- | ------ |
| Gatilhos         | O workflow executa apenas em `pull_request` e `push` para `main`.                                                                           | Verde. |
| Permissões       | `permissions.contents` é somente leitura.                                                                                                   | Verde. |
| Qualidade        | O job instala por `pnpm install --frozen-lockfile` e executa checagem estrutural, formatação, lint, typecheck, testes e build.              | Verde. |
| E2E              | O job instala pelo mesmo lockfile, abre somente Chromium e executa `pnpm test:e2e` com `VITE_USE_MOCKS=true` e API local.                   | Verde. |
| Efeitos externos | Não há `secrets.*`, SSH, cópia remota, Compose `up`, deploy, release GitHub, `supabase link`, `db push` ou deploy de Functions no workflow. | Verde. |

`apps/web/playwright.config.ts` usa `pnpm dev` em `127.0.0.1:5173`; esse
comando inicia somente o desenvolvimento local do web e mock API. Portanto, o
E2E declarado no CI não é caminho para provider ou infraestrutura remota.

## Scripts de release e limites

`scripts/package-release.sh` gera artefato ZIP, hash e manifests locais; não
contém chamada de publicação. `scripts/release-readiness.mjs` somente lê
configurações e gera um relatório local. `scripts/verify-production-config.mjs`
continua bloqueando produção enquanto aprovações, sandbox, jurídico, migração e
qualidade não forem preenchidos.

`scripts/codex-go.sh` pode iniciar Supabase local e provisionar apenas o banco
local após uma certificação de runtime; ele não é chamado pelo CI. A ausência
de um workflow de deploy é intencional: qualquer publicação continua sendo um
gate separado, com autorização e recibos de ambiente.

## Verificações executadas nesta auditoria

- Asserções textuais confirmaram permissões de leitura, instalação imutável,
  mocks no E2E e ausência de comandos/publicação ou segredos no workflow.
- `pnpm install --frozen-lockfile --offline`: aprovado, confirmando que o
  lockfile atual é instalável sem resolução nova.
- `pnpm repo:check` e `git diff --check`: aprovados.

## Pendências fora do CI

O CI não substitui a certificação do compose local, Supabase/migrations,
pgTAP/RLS, backup/restauração, sandbox de provider ou canário. Esses gates
permanecem separados e não devem ser adicionados a este workflow sem revisar
explicitamente permissões, variáveis e autorização de ambiente.
