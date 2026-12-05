---
id: EDEN-EVA-FRONTEND-MUTATION-AUDIT-20260818
status: EXECUTION_INPUT_CACHE
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Terra / Security
priority: P0_COMMAND_BOUNDARY
captured_at: 2026-08-18
scope: current_main_structure_reconfirm_at_execution_sha
---

# EVA — AUDITORIA DE MUTAÇÕES DIRETAS DO FRONTEND

## 1. Objetivo

A EVA precisa operar por Context Engine + Command Bus + Event Ledger. Esta auditoria registra os pontos já encontrados no frontend que fazem `insert`, `update`, `delete` ou `upsert` diretamente via Supabase.

Regra:

```text
PREFERÊNCIA PESSOAL DE BAIXO RISCO
→ pode permanecer com RLS forte ou migrar para command comum

MUTAÇÃO DE NEGÓCIO, AUTORIZAÇÃO, CONFIGURAÇÃO, FINANCEIRO,
AGENTE, CAMPANHA, LEAD, EQUIPE OU EFEITO
→ MIGRATE_TO_COMMAND

DELETE DE ENTIDADE REFERENCIADA OU MUTAÇÃO SEM CONTEXTO/POLICY/AUDIT
→ DENY_AS_BROWSER_MUTATION
```

A execução confirma os paths no SHA congelado, mas não refaz a descoberta do zero.

## 2. Inventário mínimo detectado

| Arquivo/superfície                                            | Tipo observado                                             | Classificação                                                    | Direção final                                                                 |
| ------------------------------------------------------------- | ---------------------------------------------------------- | ---------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| `src/components/crm/LeadSheet.tsx`                            | update de lead e insert de tarefas/atividades              | `MIGRATE_TO_COMMAND`                                             | Customer360 commands para identidade, owner, lifecycle, next action e tarefas |
| `src/pages/CrmPage.tsx`                                       | atualização operacional de CRM                             | `MIGRATE_TO_COMMAND`                                             | CRM command API com context, transition, event e audit                        |
| `src/components/crm/CrmConfigDialog.tsx`                      | criação/edição/remoção de configuração CRM/equipe/pipeline | `MIGRATE_TO_COMMAND`                                             | `/crm/configuracoes`, maker-checker quando sensível                           |
| `src/pages/Agents.tsx`                                        | update de status e hard delete de agente                   | `DENY_AS_BROWSER_MUTATION`                                       | Agent Factory versionada; retire, nunca hard delete referenciado              |
| `src/pages/AgentWizard.tsx`                                   | insert/update/upsert de agente/configuração                | `MIGRATE_TO_COMMAND`                                             | criar agente lógico/versão draft, validar, testar, aprovar e publicar         |
| `src/components/agents/wizard/WizardStep1.tsx`                | mutação de estrutura inicial                               | `MIGRATE_TO_COMMAND`                                             | draft/version commands                                                        |
| `src/components/agents/wizard/WizardStep6.tsx`                | mutação/publicação/remoção de configuração                 | `MIGRATE_TO_COMMAND` ou `DENY`                                   | publish/retire/rollback commands                                              |
| `src/components/inbox/AIControlCard.tsx` ou equivalente atual | update de controle/runtime de IA                           | `MIGRATE_TO_COMMAND`                                             | policy/capability + temporary override + expiry + audit                       |
| componente `ConversationPane` atual                           | update de conversa/controle/handoff                        | `MIGRATE_TO_COMMAND`                                             | conversation/handoff commands e Event Ledger                                  |
| `src/pages/CampaignManagerPage.tsx`                           | insert/update/upsert de campanhas/configurações            | `MIGRATE_TO_COMMAND`                                             | campaign draft/review/approve/preflight/canary/pause commands                 |
| `src/pages/ProspectingPage.tsx`                               | criação/importação de prospect/lead                        | `MIGRATE_TO_COMMAND`                                             | identity resolution, consent/base, dedupe e attribution antes do CRM create   |
| `src/components/warmup/WarmupImportDialog.tsx` ou equivalente | insert/import em aquecimento                               | `MIGRATE_TO_COMMAND`                                             | import preview/dry-run/dedupe/limits/audit                                    |
| `src/pages/v11/SellerHomeV11Page.tsx`                         | criação de atividade/ação seller                           | `MIGRATE_TO_COMMAND`                                             | seller workspace commands e next-action invariant                             |
| `src/pages/SettingsPage.tsx` — profile                        | update de nome/perfil pessoal                              | `SAFE_PERSONAL_OR_NON_SENSITIVE` sob RLS; preferir command comum | manter `/settings` personal-only                                              |
| `src/pages/SettingsPage.tsx` — blacklist                      | insert/delete/upsert de bloqueios ligados a device/user    | `MIGRATE_TO_COMMAND`                                             | mover suppression empresarial para CRM/Comunicação; global/multichannel scope |

## 3. Varredura obrigatória no SHA final

Buscar em `src/**` e código carregado no browser:

```text
.from(...).insert(...)
.from(...).update(...)
.from(...).delete(...)
.from(...).upsert(...)
.rpc(...)
.functions.invoke(...)
```

Para cada ocorrência registrar:

```text
path
line
entity/table/rpc/function
action
actor/context
empresa/product scope
capability/policy
idempotency
state transition
event/reason
audit/receipt
classification
replacement command
negative tests
```

RPC/Function não é automaticamente segura: validar implementation, grants, context e capability.

## 4. Exceções permitidas

Uma escrita de browser só pode permanecer quando todas forem verdadeiras:

- dado pessoal não sensível do próprio usuário;
- nenhuma regra de negócio cross-entity;
- RLS restringe estritamente ao usuário;
- sem efeito externo;
- sem aprovação/maker-checker;
- sem necessidade de idempotência complexa;
- audit suficiente;
- teste negativo prova cross-user/tenant deny.

Mesmo nessas exceções, o Command Bus comum pode ser preferido para consistência.

## 5. Command contract mínimo

```text
command_id
command_type
actor_user_id
empresa_id
product_id / unit_id quando aplicável
aggregate_type / aggregate_id
expected_version
idempotency_key
reason_code
payload schema-versioned
requested_at
```

Resposta:

```text
accepted/rejected
state/version
emitted_event_id
receipt_id
reason_code
next_action
```

## 6. Testes mínimos

- direct sensitive table write denied;
- command without context/capability denied;
- cross-tenant denied;
- duplicate idempotency key produces one transition/event;
- stale expected version conflicts safely;
- invalid state transition denied;
- self-approval denied;
- agent hard delete denied;
- campaign activation without approval/preflight denied;
- lead import without dedupe/consent evaluation denied;
- suppression applies globally and immediately;
- command event/audit/receipt persisted atomically;
- frontend optimistic state rolls back on rejection.

## 7. Definition of Done

```text
all frontend mutations inventoried
+ every sensitive write migrated to command
+ every exception justified/tested
+ hard deletes removed from referenced domains
+ command/event/audit contracts applied
+ remaining_sensitive_direct_browser_writes = 0
```
