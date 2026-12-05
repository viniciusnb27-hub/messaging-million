# Auditoria estática de efeitos externos — 2026-09-22

## Escopo e limite

Esta auditoria leu apenas arquivos versionados do `yatta-super-gestor`.
Nenhum provider, VPS, EVA, Supabase remoto, migration, deploy, DNS ou dado
real foi acessado. As conclusões abaixo descrevem o código e a configuração
do piloto; não são comprovante de execução online nem homologação de provider.

## Evidências verificáveis

| Controle                   | Evidência estática                                                                                                                                                                                                                                                           | Resultado                                                                                 |
| -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Configuração do piloto     | `deploy/.env.pilot.example` fixa `PAGLOG_MODE`, `MOBIMEDICAL_MODE`, `SIGNATURE_MODE` e `NOTIFICATION_MODE` como `fake`; também fixa `VITE_USE_MOCKS=true` e `PROVISION_DRY_RUN=true`.                                                                                        | Verde para a configuração versionada do piloto.                                           |
| Configuração dos tenants   | `tenants/luto-cruzeiro.json` e `tenants/celomar-patrimonio.json` definem EVA, Paglog, MobiMedical e assinatura como `FAKE`. Ambos mantêm `productionSalesBlocked=true`.                                                                                                      | Verde para os manifestos atuais.                                                          |
| Limite da stack do piloto  | `deploy/docker-compose.pilot.yml` sobe apenas `web` e `mock-api`; o web é compilado com mocks e a API fica somente na rede interna do piloto.                                                                                                                                | Verde para a composição estática; não confirma containers ativos.                         |
| Adaptadores do mock        | `apps/mock-api/src/server.ts` instancia `FakePaglogProvider`, `FakeMobiMedicalProvider` e `FakeSignatureProvider`. As implementações em `packages/integrations/src/fake-*.ts` usam estado em memória e identificadores/URLs locais ou de demonstração; não há `fetch` nelas. | Verde para o caminho usado pelo mock API.                                                 |
| Cobrança e assinatura fake | `FakePaglogProvider` valida split e idempotência antes de criar um identificador `fake_charge_*`; `FakeSignatureProvider` cria envelope e evidência sintéticos.                                                                                                              | Verde; os testes dos adaptadores passaram localmente.                                     |
| Telemedicina fake          | `FakeMobiMedicalProvider` cria apenas beneficiário sintético, sem cliente HTTP e sem dado clínico persistido pelo adaptador.                                                                                                                                                 | Verde; os testes dos adaptadores passaram localmente.                                     |
| Webhooks                   | As funções `paglog-webhook`, `mobimedical-webhook` e `signature-webhook` exigem cabeçalho fake no modo `fake`; fora dele exigem segredo e HMAC antes de persistir na inbox.                                                                                                  | Verde como guardrail de autenticação de entrada; não é homologação de assinatura oficial. |
| Saída para terceiros       | `outbox-worker` retorna sem chamada para EVA e notificações no modo `fake`. Para Paglog, o modo `fake` cria resposta sintética; o único `fetch` de adaptador está no ramo não-fake e requer endpoint e segredo.                                                              | Verde para o modo fake; ver limite abaixo.                                                |
| Bloqueio de produção       | `config/production-readiness.json` mantém aprovação geral, providers, jurídico, migração e qualidade como `false`; `scripts/verify-production-config.mjs` recusa a produção enquanto qualquer um desses campos estiver pendente.                                             | Verde como bloqueio estático.                                                             |

## Limites e pendências encontrados

1. Os Edge Functions leem os modos diretamente de `Deno.env`. O validador
   `parseServerEnv` aceita somente `fake`, `sandbox` e `production`, e exige
   credenciais para os dois últimos, mas não é importado pelas Functions.
   Portanto, a proteção efetiva do piloto é manter as variáveis da stack em
   `fake`; qualquer modo diferente de `fake` habilita o ramo de adaptador onde
   houver endpoint e segredo.
2. A stack `docker-compose.pilot.yml` não implanta Edge Functions. A auditoria
   não comprova quais variáveis, se houver, estão configuradas numa instância
   Supabase externa.
3. `scripts/launch-pilot-today.sh` e `scripts/codex-go.sh` definem
   `PROVISION_DRY_RUN=false` antes de executar provisionamento local. Eles não
   fazem parte da ativação da stack Docker do piloto e não devem ser usados
   como comando de publicação enquanto o banco local não estiver certificado.
4. Os providers reais continuam pendentes de documentação oficial, sandbox,
   credenciais, contratos de webhook e homologação. Nenhuma evidência nesta
   auditoria autoriza Paglog, MobiMedical, assinatura ou notificações reais.

## Gate antes de qualquer mudança de modo

Somente depois de sandbox aprovado e de uma revisão explícita devem ser
alterados modos ou endpoints. O gate exige: configuração validada, segredo fora
do repositório, adapter oficial testado em sandbox, autenticação de webhook,
idempotência/reconciliação comprovadas, backup/restauração aprovados e recibo
separado de publicação. Sem todos esses recibos, manter os modos em `fake` e
usar apenas os fluxos sintéticos do mock API.

## Verificações executadas nesta auditoria

- `pnpm --filter @yatta/integrations test`: 2 arquivos e 4 testes aprovados.
- `pnpm --filter @yatta/config typecheck`: aprovado.
- `pnpm production:check`: recusou a configuração atual com saída 2, como
  esperado, por falta de aprovações geral, jurídica e de sandbox dos providers.
- Prettier, `pnpm repo:check` e `git diff --check`: aprovados.
