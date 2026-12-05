# Provisionamento

```bash
pnpm tenant:validate -- --config tenants/cliente.json
pnpm tenant:plan -- --config tenants/cliente.json
PROVISION_DRY_RUN=false pnpm tenant:provision -- --config tenants/cliente.json
pnpm tenant:smoke -- --config tenants/cliente.json
```

O provisionamento deve ser idempotente e criar organização, unidades, branding,
domínios, módulos, flags, catálogo vertical, integrações, roles e admin inicial.
