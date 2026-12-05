# Auditoria estática de RLS, migrations e pgTAP — 2026-09-22

## Escopo e limite da evidência

Esta auditoria leu somente arquivos versionados. Não iniciou Supabase, não
aplicou migration, não executou pgTAP, não consultou VPS/EVA/Supabase remoto e
não usou dados reais. Portanto, os itens abaixo são evidência estática, não
certificação dinâmica de RLS.

## Inventário verificado

- `supabase/migrations` contém 55 migrations SQL.
- Cinco arquivos pgTAP declaram 113 assertions:
  - `001_schema.test.sql`: 27;
  - `002_rls.test.sql`: 6;
  - `003_assets_security.test.sql`: 25;
  - `003_super_gestor.test.sql`: 34;
  - `004_manual_customer_contract.test.sql`: 21.
- A busca estática encontra `enable row level security` em 22 arquivos de
  migration, 155 declarações de `create policy` e `security_invoker` em 16
  arquivos de migration.
- `scripts/sql-static-check.mjs` foi executado com sucesso: 55 migrations, sem
  diagnóstico de parênteses, ausência de statement ou término de arquivo.

## Cobertura observada

- `002_rls.test.sql` exige as políticas esperadas de `organizations` e
  `profiles` e confirma RLS ativa em `people`, `contracts`, `charges` e
  `audit_logs`.
- `003_assets_security.test.sql` confirma RLS ativa nas entidades patrimoniais
  e de portal de pagamento, e verifica que as tabelas públicas de pagamento não
  possuem política direta para `anon` ou `public`.
- `003_super_gestor.test.sql` confirma RLS ativa em `customer_accounts` e
  `payment_portal_subjects`.
- `004_manual_customer_contract.test.sql` confirma a RLS ativa em
  `customer_accounts`, o contrato de Customer 360 e o FK composto do vendedor
  pelo `organization_id`.
- A visão `app_customer_360_directory` é criada com `security_invoker = true`;
  a migration posterior preserva essa propriedade ao ampliar o contrato de
  cadastro manual.

## Lacunas que continuam sem prova dinâmica

Não há, nos arquivos `supabase/tests`, teste que configure identidades de dois
tenants e prove tentativa de `select`, `insert` ou `update` negada entre eles.
Também não há teste versionado que execute `set role`, configure contexto JWT ou
valide `auth.uid()` para essa negativa. As assertions existentes de
`row_security_active` provam que RLS está habilitada, não que cada política
isola corretamente todas as operações.

A suíte pgTAP ainda não pode ser executada no bootstrap atual: a história local
falha na migration 025 por recriar `billing_schedules_touch_updated_at`, já
criado pela migration 005. Este fato está documentado em
`validation/supabase-local-certification-20260922.md`.

## Próximo gate verificável

Após a reconciliação documentada da história de migrations, a certificação deve
executar em Supabase local: migrations e seed do zero, geração de tipos,
`pnpm db:test`, e cenários positivos e negativos com dois tenants distintos.
Somente então RLS multi-tenant pode ser marcada como comprovada.
