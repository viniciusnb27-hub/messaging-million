# Mapa da implementação

| Capacidade            | Local                                           |
| --------------------- | ----------------------------------------------- |
| Dinheiro              | `packages/domain/src/money.ts`                  |
| Preço                 | `packages/domain/src/pricing.ts`                |
| Split                 | `packages/domain/src/split.ts`                  |
| Comissão              | `packages/domain/src/commission.ts`             |
| Estados               | `packages/domain/src/state-machine.ts`          |
| Eventos               | `packages/domain/src/events.ts`                 |
| Paglog interface      | `packages/integrations/src/payment-provider.ts` |
| Paglog fake           | `packages/integrations/src/fake-paglog.ts`      |
| Paglog real bloqueado | `packages/integrations/src/paglog-provider.ts`  |
| MobiMedical fake      | `packages/integrations/src/fake-mobimedical.ts` |
| Assinatura fake       | `packages/integrations/src/fake-signature.ts`   |
| EVA                   | `packages/integrations/src/eva-connector.ts`    |
| Banco                 | `supabase/migrations`                           |
| Webhooks              | `supabase/functions`                            |
| Interface             | `apps/web/src`                                  |
| API mock              | `apps/mock-api/src`                             |
| Demo E2E              | `tools/demo/src/demo.ts`                        |
| API                   | `openapi`                                       |
| Execução Codex        | `codex` e `prompts`                             |
