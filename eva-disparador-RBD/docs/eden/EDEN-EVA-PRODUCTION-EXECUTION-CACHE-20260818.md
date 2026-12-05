---
id: EDEN-EVA-PRODUCTION-EXECUTION-CACHE-20260818
status: EXECUTION_INPUT_CACHE
parent_authority: EDEN-EVA-FINAL-IMPLEMENTATION-ALL-IN-20260818
owner: Eden / Terra
captured_at: 2026-08-18
production_mutation_authorized: false
---

# EVA — cache de produção para a execução final

## 1. Objetivo

Este arquivo existe para impedir que a próxima execução gaste tempo reaprendendo a topologia, autoridades e riscos já conhecidos de produção.

Terra deve começar por este cache e executar somente uma reconciliação delta. Não refazer investigação histórica domínio por domínio.

## 2. Fonte canônica

- repositório único autorizado: `yattatecnologia-stack/eva-disparador`;
- projeto Supabase: `cuzhggjtfamlhdvbzafj`;
- frontend/server, migrations, Edge Functions, CRM, ERP nativo, Cofre, campanhas, agentes e dispatch pertencem a este repositório;
- repositórios `install-with-ease`, `paglog-one`, `GestorUsuarios`, `yattaacademy` e `gestor-clinica` não podem publicar objetos EVA/Supabase como autoridade concorrente;
- produção é forward-fix only.

## 3. Topologia de produção já conhecida

### Web/release

- URL pública de readiness: `https://crm.yattatecnologia.com/readyz`;
- release é identificada por SHA Git completo de 40 caracteres;
- resposta pública expõe `X-EVA-Release`/`x-eva-release`;
- deploy oficial usa worktree imutável em `/opt/evadisparador/releases/<sha>`;
- checkout limpo/fonte de release: `/opt/evadisparador/release-source`;
- checkout persistente `/opt/evadisparador/app` não é build context autoritativo;
- exatamente um web gerenciado e um scheduler gerenciado devem estar ativos;
- ambos devem usar o mesmo SHA/release label;
- stable Caddy é o proxy interno e Traefik é a borda externa;
- Caddy só é trocado depois de candidate `/readyz` saudável;
- release anterior permanece disponível para rollback de aplicação;
- migrations não recebem rollback automático.

### Workflow oficial

`.github/workflows/deploy-production.yml`:

1. recebe `release_sha` já validado;
2. exige SHA ancestral de `main`;
3. migrations e Edge Functions só são tocadas por inputs explícitos;
4. Edge Functions remotas inesperadas são preservadas, não podadas;
5. deploy do VPS usa worktree destacada por SHA;
6. executa `scripts/deploy-production-vps.sh` e `scripts/verify-production-vps.sh`.

## 4. Estado atual que DEVE ser capturado uma única vez na largada

O SHA ativo exato de produção não deve ser inferido de documentação antiga.

Executar uma única captura read-only e persistir como evidência:

```bash
curl --fail --silent --show-error --dump-header - --output /dev/null \
  https://crm.yattatecnologia.com/readyz
```

Extrair `X-EVA-Release`.

No VPS autorizado, capturar sanitizadamente:

```bash
cat /opt/evadisparador/production/releases/active-release
cat /opt/evadisparador/production/releases/active-container
cat /opt/evadisparador/production/releases/active-scheduler

docker ps --filter label=com.yatta.eva.role=web --format '{{.Names}} {{.Image}} {{.Status}}'
docker ps --filter label=com.yatta.eva.role=scheduler --format '{{.Names}} {{.Image}} {{.Status}}'
```

Esses valores viram `CURRENT_PRODUCTION_SHA`, `CURRENT_WEB`, `CURRENT_SCHEDULER` da execução e não são redescobertos pelas lanes.

## 5. Supabase — regra de reconciliação

Produção historicamente possui migrations/Functions à frente de `main`. Portanto:

- nunca `prune` Function remota por não existir no Git;
- nunca reaplicar migration por filename apenas;
- ler migration history real antes de reservar timestamps;
- inventariar toda Function ativa com source/config/owner/JWT policy;
- diferenças são classificadas `KEEP_REMOTE | HARVEST_TO_MAIN | SUPERSEDED_AFTER_PROOF | INVESTIGATE`;
- mass deploy de Functions é proibido enquanto houver drift não reconciliado;
- migrations da implementação final são aditivas/forward-only e devem reutilizar autoridades existentes.

## 6. Autoridades de dados já observadas em produção

### CRM

`crm_leads` já é autoridade de lead e contém ownership/routing/lifecycle/empresa. A implementação final deve estender/reutilizar, nunca criar segunda tabela de lead.

### Pipeline

`pipeline_stages` já é autoridade de estágios. Sem segundo pipeline engine.

### Equipe comercial

`commercial_teams` já possui supervisor/manager/franchise linkage. A equipe Home Office MobiMedical e Juliana como supervisão devem ser reutilizadas, nunca duplicadas.

### Finance

Preservar/reutilizar:

- `eva_finance_contracts`;
- `eva_finance_payments`;
- `eva_finance_receivables`;
- `eva_finance_payables`;
- `eva_finance_sales_allocations`;
- `eva_finance_commission_rules`;
- `eva_finance_franchise_programs`.

Finance V11/Treasury/Wallet devem estender a autoridade única; é proibido segundo ledger/journal/writer.

### Acesso

- `user_roles` já existe;
- `crm_empresa_members.permissions` já participa do escopo operacional;
- capabilities/positions novas devem ser aditivas e fail-closed;
- não remover grants atuais até negativos comprovarem substituição.

## 7. Workers/providers conhecidos

- `blast-processor` atualmente concentra supressão, device pool/health, rendering, provider send, unknown-delivery e persistência pós-envio; harvest deve preservar esses invariantes ao eleger dispatch único;
- `process-message-worker` usa `agent_message_jobs`;
- `supabase/functions/_shared/whatsappProvider.ts` é reutilizável;
- PGMQ está disponível para instalação, mas não deve criar segunda autoridade de dispatch;
- efeitos externos continuam separados por Integration/Effect Registry e GO granular.

## 8. Legado/infra conhecido

- não restaurar Portal-first/Central como login;
- resíduos Portal/Central só permanecem enquanto houver caller comprovado;
- `erp.yattatecnologia.com` teve historicamente split com Paglog candidates; não retirar rota/serviço sem provar que APIs/dados foram absorvidos;
- imagens/releases históricas são forenses, não autoridade;
- PR #146 / `batch/rehearsal-eva-full-20260817` diverge de `main` e é somente fonte de harvest seletivo, nunca merge direto.

## 9. Delta pré-calculado útil

No momento desta preparação, `main` contém todos os documentos/prebuilds finais e está divergido da branch rehearsal. A rehearsal possui código útil em Academy, Orquestra, Seller, Finance, Treasury, Dispatch, ElevenLabs e Salvy, mas também centenas de commits/arquivos históricos.

Regra de harvest:

```text
MAIN CURRENT
-> locate equivalent authority
-> compare one domain/path
-> harvest only superior compatible code/tests
-> tiny adapt to current authority
-> directed QA
```

Nunca fazer rebase/merge global da rehearsal.

## 10. Stop conditions da execução

Parar somente a lane afetada se encontrar:

- necessidade de alterar Supabase Auth/callback/session atuais;
- migration destrutiva;
- segundo ledger/CRM/policy/MCP/dispatch/product authority;
- RLS/capability widening;
- secret em frontend/log/trace;
- provider real sem GO;
- produção atual não identificável por `/readyz` + VPS;
- remote Supabase object sem source/owner suficiente para alteração segura.

Lanes independentes continuam.

## 11. Resultado deste cache

A próxima execução NÃO deve gastar tempo descobrindo novamente:

- qual repo é canônico;
- qual Supabase é canônico;
- qual URL valida release;
- como o VPS organiza releases;
- que web+scheduler devem usar o mesmo SHA;
- que Supabase remoto pode estar à frente;
- quais tabelas CRM/Finance já são autoridades;
- que PR #146 é harvest-only;
- que Portal-first não volta;
- que efeitos externos são gates separados.

Só capturar o estado volátil atual e trabalhar por delta.
