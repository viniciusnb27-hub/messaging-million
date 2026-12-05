---
id: EDEN-EVA-FULL-EDEN-UNDER10-PROJECT-20260818
status: PREBUILD_PROJECT_AUTHORITY_V2
owner: Eden / Terra
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
created_at: 2026-08-18
branch: prep/eva-full-eden-under10-20260818
machine_manifest: docs/eden/specs/eva-full-eden-under10-project-20260818.json
execution_prompt: docs/eden/EDEN-EVA-FULL-EDEN-UNDER10-CODEX-FINAL-EXECUTION-PROMPT-20260818.md
preflight_runner: scripts/eden/eva-full-eden-prebuild-one-shot.sh
final_target: EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
final_direct_execution_hard_ceiling_seconds: 600
external_effects: OFF
---

# EVA — Super Implementação única do Éden

## Objetivo

Pré-construir e certificar **todo o delta interno conhecido W0–W6** para que a rodada final não faça descoberta, arquitetura ou implementação aberta. Nenhum escopo é cortado para cumprir tempo.

```text
PREBUILD
→ código/migrations/UI/commands/events/workflows completos
→ negativos e segurança completos
→ integração H1–H7
→ full QA no SHA candidato
→ evidence + seal

FINAL_EXECUTE
→ drift/seal
→ checks dirigidos paralelos
→ evidence
→ hard fail >600s
```

A fonte exaustiva de escopo é o machine manifest + coverage matrix + remaining-code ledger. Este documento é o mapa humano, não uma segunda lista concorrente.

## Autoridades

- GitHub/Éden: negócio, arquitetura, escopo e decisões.
- Supabase Auth: identidade autenticada única.
- Customer/CRM: identidade única de cliente.
- Product Authority: produtos e entitlements.
- Context Engine: actor/empresa/produto/capability/policy.
- Command/Event: mutações e fatos de negócio.
- Dispatch: efeito de comunicação único.
- Finance V11: ledger financeiro único.
- Integration Registry: providers e readiness.
- Policy/Security: fail-closed e governança.

Não criar segunda autoridade equivalente.

## Clínica nativa — override obrigatório

Autoridade completa:

```text
docs/eden/EDEN-EVA-CLINIC-NATIVE-PR156-OVERRIDE-20260818.md
docs/eden/specs/full-eden-under10/clinic-native.json
```

Regras:

```text
CLIENT = identidade de toda pessoa atendida
PATIENT = contexto clínico do mesmo CLIENT
PAYER / DEPENDENT / BENEFICIARY = relações entre CLIENTs
CLINIC = Product EVA
WHITE-LABEL = ClinicProvider
```

Dependente pode existir sem login próprio. O responsável só opera beneficiário com relação vigente + empresa + produto + entitlement + capability + policy. Dados clínicos são segregados e não alimentam scoring/mídia.

Clinic não pertence a Agent. `agent_clinic_config` permanece apenas como compatibilidade até callers serem provados/reconciliados. Reusar MobMedical adapters, `appointments`, `AppointmentsPage` e reminders antes de criar substitutos. Portal alvo `/cliente/saude`, fora do backoffice interno. Browser nunca recebe secret nem chama provider diretamente.

Delta clínico: materialização direta alvo `<=240s`, incorporada às lanes existentes e sem fase final serial própria.

## W0–W6

### W0 — fatos e reconciliação

Main/runtime/SHA, migrations, Edge/JWT, RLS/grants/SECURITY DEFINER, efeitos/finance, autoridades, Clinic callers/provider boundary/appointments, timestamps e H1–H7.

### W1 — contexto, cliente, produto e pessoas

Context/Identity/AuthZ, CRM/Customer360, Product Registry/Context, Seller, People/RH, Academy interna, Clinic CLIENT/payer/dependent/Product/portal, aquisição/parceiros, onboarding/CS/support.

### W2 — controle e automação

Command Bus, Event Ledger/Reason, Policy/Knowledge/Brand, Agent Factory, Orquestra, Workflow Studio, MCP Internal/Notion/ChatGPT/Codex, Integration Control Plane, ClinicProvider, Search/Command Palette, Notifications, Data Quality, Contracts/Obligations e Rollout.

### W3 — efeitos e operação

Dispatch único, Control Tower, handoff/SLA/recovery, Voice/ElevenLabs, Salvy/WhatsApp/email default-off, post-sale/billing, Clinic appointment idempotency/reconciliation/reminder boundary.

### W4 — gestão e finanças

Strategy/Portfolio/Projects, Finance O2C/P2P, Treasury, collections, suppliers/docs/expenses/cards/assets/allocations, close/lock, accounting, intercompany, planning, unit economics, RH/franchise/BI/tenders, Incident e Security Center, incluindo Clinic finance/privacy boundaries.

### W5 — hardening

Privacy/LGPD, retention/purge/legal hold, RLS/tenancy/capability/client negatives, SECURITY DEFINER revoke-by-default, secrets/webhooks/CSP, PII/PHI, accessibility/mobile/states, browser-write elimination, legacy compatibility e runbooks.

### W6 — prova integrada

Lead-to-Cash, Service-to-Value, P2P, R2R, Hire-to-Perform, Product-to-Operate, Strategy-to-Execution, Govern-to-Improve, cross-tenant/product/client/capability, idempotency/concurrency/race/load, readiness/SHA/evidence e Clinic mandatory proofs.

## Agentes

```text
Luna A → Context/Customer/Product/People/Academy/Clinic client+portal
Luna B → Command/Event/Governance/Agents/Workflows/MCP/ClinicProvider
Luna C → Dispatch/Control Tower/Channels/Voice/Clinic appointments
Luna D → Strategy/Finance/Management/Security/Clinic RLS+privacy+finance
Terra  → fact pack, reservations, H1–H7, decisões, revisão crítica, integração, QA, evidence e seal
Sol    → DENY_BY_DEFAULT
```

Sol não é requisito de PASS. Só pode ser chamado se Terra documentar um bloqueio P0 não resolvido, com reason code e dossier mínimo. Não usar Sol como reviewer rotineiro.

## Paralelismo e conflitos

Lunas trabalham somente em paths reservados. Terra serializa H1–H7:

```text
H1 Auth/Context/capability/RLS
H2 migrations/schema
H3 Orchestrator/Dispatch/Effects/MCP/Workflows/Provider commands
H4 Finance/Treasury/Close/Intercompany
H5 App/routes/sidebar/product/hubs
H6 Command/Event/Customer lifecycle
H7 Security/privacy/secrets/retention
```

Isso inclui os pontos onde o Éden Runtime Brain, Academy, CRM, Finance e Clínica compartilham rotas/schema. Nenhuma lane sobrescreve outra silenciosamente.

## Reuse-first

```text
CURRENT MAIN
→ MATERIALIZED PREBUILD
→ SELECTIVE HARVEST
→ TINY ADAPT
→ TRUE NEW CODE
```

PRs históricas são fontes imutáveis de harvest, nunca merge/rebase global. Orquestra PR154 já está em main. A Clínica reutiliza o adapter/agenda existentes. O Éden Brain da própria PR156 é tratado como implementação concorrente observada e entra no mesmo H1/H2/H5/H7 antes do selo.

## Segurança

- preservar Supabase SSO/session/callback/redirect;
- service-role nunca no browser;
- Clinic provider secrets fora de frontend/log/trace;
- nenhum CPF completo/magic link/conteúdo clínico em evidence geral;
- cross-client/company/product/capability fail closed;
- legal hold precede purge;
- UNKNOWN financeiro/provider não recebe blind retry;
- dados clínicos não alimentam RAG/comercial/scoring;
- efeitos reais permanecem OFF.

O Éden Runtime Brain também deve manter UI e banco alinhados a `admin/c_level`; `operator` não pode acessar tabelas do Éden por caminho direto.

## Estado de preparação e tempos

O PREBUILD pesado continua sendo trabalho de programação, não a rodada final. O manifest mantém a estimativa atual baseada no ledger/harvest. Não prometer Under-10 enquanto houver `NOT_IMPLEMENTED`.

Após prebuild completo:

```text
FINAL_EXECUTE alvo = 300–480s
hard ceiling = 600s
Clinic delta = sem segunda fase; alvo de materialização direta <=240s
Eden Brain = runner próprio <=300s, subordinado ao mesmo SHA/selo global
```

Não reduzir testes para cumprir relógio.

## Definition of Done

Somente `SEALED_FULL_EDEN_PREBUILD_CERTIFIED` quando:

- remaining-code ledger fechado;
- coverage/high-risk/business suites provados;
- Clinic mandatory proofs PASS no mesmo sealed HEAD;
- Clinic zeros = 0;
- Éden Brain migration/auth boundary selado;
- migrations + pgTAP PASS;
- typecheck/lint/unit/integration/E2E/build PASS;
- secret/dependency/security gates PASS;
- cross-tenant/product/client/capability negativos PASS;
- H1–H7 integrados sem autoridade concorrente;
- full precertification e content-addressed seal no mesmo HEAD;
- external effects OFF.

## Entrada da próxima execução

Use **somente**:

```text
docs/eden/EDEN-EVA-FULL-EDEN-UNDER10-CODEX-FINAL-EXECUTION-PROMPT-20260818.md
```

Primeiro:

```bash
bash scripts/eden/eva-full-eden-prebuild-one-shot.sh check
```

Não executar o runner final enquanto o prebuild não estiver certificado.
