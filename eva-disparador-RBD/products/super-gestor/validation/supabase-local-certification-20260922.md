# Certificação local do Supabase — 2026-09-22

## Escopo

Certificação exclusiva do projeto local `yatta-super-gestor`. Nenhum VPS, EVA,
projeto Supabase remoto, provider externo ou dado real foi acessado.

## Resultado

**Bloqueado durante o bootstrap local.** O Supabase CLI 2.117.0 iniciou o
Postgres local e aplicou migrations até `202609200025_universal_billing_core.sql`.
O primeiro erro foi:

```text
ERROR: trigger "billing_schedules_touch_updated_at" for relation
"billing_schedules" already exists (SQLSTATE 42710)
```

O trigger já é criado em `202609200005_operations_jobs.sql`; a migration 025 o
cria novamente sem proteção de idempotência. Como a falha ocorre antes das
migrations 026–055, a nova migration de Customer 360 e a suíte pgTAP não podem
ser aplicadas neste bootstrap.

## Evidências estáticas concluídas

- `pnpm db:static`: aprovado para 55 migrations.
- Domínio: 16 testes aprovados.
- Web: 8 testes aprovados.
- TypeScript web: aprovado.
- `git diff --check`: aprovado.

Essas verificações não substituem a execução pgTAP nem a prova dinâmica de RLS.

## Retomada segura

1. Corrigir a duplicação de trigger na história de migrations antes de repetir
   um bootstrap do zero. A correção precisa ser decidida por quem controla a
   história de migration, pois uma migration posterior não é alcançada enquanto
   a 025 falha.
2. Executar `pnpm exec supabase start --yes` apenas no diretório deste projeto.
3. Com a pilha saudável, executar `pnpm db:reset`, `pnpm db:types` e
   `pnpm db:test` e anexar as saídas redigidas ao gate de certificação.

## Rollback local

O CLI já encerrou a pilha do projeto após a falha; não há container
`supabase_db_luto-cruzeiro-platform` em execução e nenhuma reversão adicional
é necessária. Se uma tentativa posterior deixar a pilha local ativa, o retorno
seguro ao estado parado é `pnpm exec supabase stop`. Não executar reset ou
remoção de volumes sem uma autorização específica, pois essas ações descartam
apenas dados locais, mas são destrutivas.
