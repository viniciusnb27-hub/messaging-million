# EVA authentication and SSO regression baseline

## Frozen boundary

This baseline protects the currently deployed EVA authentication contract. Product work must not edit authentication or deployment identity as a side effect.

Do not modify these areas in feature changes unless the change is an explicitly isolated authentication release:

- `src/pages/Login.tsx`
- `src/hooks/useAuth.ts`
- `src/stores/authStore.ts`
- Portal SSO validation or proxy paths
- Production environment variables, domains, Docker aliases, or database authentication state

## Required behavior

- The public EVA entry redirects directly to `https://crm.yattatecnologia.com/login`; it does not establish a Central/Portal session or mint an SSO token.
- A local deep link is preserved in `next`; external and protocol-relative destinations are rejected.
- EVA authenticates only through `eva-auth-login` and establishes the resulting Supabase session locally.
- Password reset, logout and approved deep links remain EVA routes.
- `/auth/portal-session` remains a compatibility endpoint until its callers are proven absent; it is not part of the normal EVA login path.
- Empresa selection is per authenticated user. A valid selection is preserved; a stale selection is replaced only by the first authorized empresa.

## Regression commands

Run before merging any EVA UI, finance, Academy, ClÃ­nica, or Mobi change:

```powershell
pnpm vitest run tests/unit/auth-sso-regression-contract.test.ts tests/unit/login-routing-contract.test.ts tests/unit/central-portal-direct-eva-entry.test.ts tests/unit/server-readiness.test.ts
pnpm playwright test tests/e2e/eva-brand.spec.ts tests/e2e/eva-v11-gates.spec.ts
```

The authenticated E2E smoke is performed separately against the approved homologation account. Automated browser tests must not use real user credentials or modify production data.

## Change control

Any failed test in this baseline blocks the feature release. Authentication fixes must be reviewed, tested, and deployed separately from domain or UI work.
