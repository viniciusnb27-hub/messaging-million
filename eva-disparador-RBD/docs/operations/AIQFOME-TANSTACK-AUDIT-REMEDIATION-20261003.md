# Aiqfome release: TanStack audit remediation

## Scope and authorization

The owner authorized the coordinated TanStack/Chokidar update on 2026-10-03
after the candidate failed the unchanged production dependency audit for
`braces` (GHSA-vfj7-8cjw-p6xm). This does not authorize an application deploy,
migrations, other Edge Functions, catalog activation, or timer activation.

## Dependency correction

- Pin `@tanstack/react-start` to `1.168.60`, `@tanstack/react-router` to
  `1.170.41`, and `@tanstack/router-plugin` to `1.168.42`.
- Remove the old `start-server-core: 1.167.30` override in both package-manager
  manifests. Start's exact internal dependencies now select server core
  `1.169.39` and plugin core `1.171.49` instead of mixing internal generations.
- The new router plugin uses Chokidar 5 and no longer brings Chokidar 3's
  production `braces` dependency. Do not ignore the advisory or invent a patch
  version. Development-only dependency paths may still contain `braces`;
  this is not a claim that all dependency findings are eliminated.
- Regenerate Bun and pnpm lockfiles with the package managers, preserving other
  direct dependency declarations, Vite, React, and supply-chain age guards.
- Refresh Deno's workspace metadata through the actual Edge Function check.
- Regenerate the route tree with the new generator; route IDs and paths remain
  unchanged. Accept the public `ErrorComponentProps` contract (`error: unknown`)
  without exposing error contents in the UI.

The three direct TanStack versions were published on 2026-09-30, more than
24 hours before installation. No release-age exception was added.

## Local verification

- `pnpm audit --prod --audit-level=high`: exit 0; 1 low and 20 moderate findings,
  no high or critical findings reported.
- Application typecheck: passed after adopting `ErrorComponentProps`.
- Local build: passed; not evidence of a production application release.
- Deno check of all 104 repository Edge Functions: passed.
- Server/readiness/LLM/patient-host/clinic-return tests: 39 passed.
- New root boundary tests: 2 passed, covering Error and non-Error values,
  generic fallback text, original-value reporting, and retry behavior.
- Desktop and mobile login/error-route Playwright smoke: 10 passed.

Full candidate CI, merge, exact main-push CI, packaging, and the scoped deploy
remain separate release gates. This record does not assert those gates passed.

## Publication boundaries

The only permitted Edge Function in the Aiqfome manifest remains
`aiqfome-integration-status`. Host installation and collector activation require
the documented operational host, authorization reference, secret provisioning,
backup/retention policy, and separate timer gate. Public catalog collection does
not imply CRM lead import.

## Primary references

- [GitHub advisory](https://github.com/advisories/GHSA-vfj7-8cjw-p6xm)
- [React Start changelog](https://github.com/TanStack/router/blob/%40tanstack%2Freact-start%401.168.60/packages/react-start/CHANGELOG.md)
- [React Router changelog](https://github.com/TanStack/router/blob/%40tanstack%2Freact-router%401.170.41/packages/react-router/CHANGELOG.md)
- [Router plugin changelog](https://github.com/TanStack/router/blob/%40tanstack%2Frouter-plugin%401.168.42/packages/router-plugin/CHANGELOG.md)
