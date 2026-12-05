---
id: EDEN-EVA-SECURITY-AND-TRUST-FINAL-20260818
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-FINAL-IMPLEMENTATION-ALL-IN-20260818
owner: Eden / Security / Terra
priority: P0_SECURITY
production_mutation_authorized: false
---

# EVA — MODELO FINAL DE SEGURANÇA, PRIVACIDADE E CONFIANÇA

## 1. Objetivo

A EVA controla operações comerciais, financeiras, assistenciais, administrativas e integrações. Portanto, segurança não pode ser uma revisão posterior: ela é parte do command path e da experiência C-Level.

```text
IDENTITY
→ CONTEXT
→ CAPABILITY
→ POLICY
→ COMMAND
→ EFFECT
→ RECEIPT
→ AUDIT
```

Falha em provar qualquer elo deve resultar em deny/fail-closed para ação sensível.

## 2. Achados históricos que precisam de reconciliação na captura W0

Os documentos históricos registraram riscos que não podem ser presumidos como atuais nem esquecidos:

- credencial administrativa previamente compartilhada;
- acesso demo privilegiado em sistema legado;
- rate limiting contornável;
- funções `SECURITY DEFINER` com grants excessivos;
- webhooks aceitando token em query string;
- Functions `verify_jwt=false` dependentes de auth manual;
- documentos protegidos apenas no frontend;
- CSP com `unsafe-eval`/`unsafe-inline`;
- redes Docker compartilhadas;
- 57 tabelas `private` sem RLS no snapshot de 15/08;
- 22 funções privilegiadas executáveis por anon e 172 por authenticated naquele snapshot;
- credenciais legadas em tabelas públicas;
- gates críticos sem audit;
- estado live historicamente divergente do Éden.

W0 deve classificar cada achado:

```text
CONFIRMED_CURRENT
FIXED_WITH_EVIDENCE
NOT_APPLICABLE
SUPERSEDED
INVESTIGATE
```

Nenhum achado histórico é fechado apenas porque um documento novo foi criado.

## 3. Identity e acesso

- Supabase Auth é autoridade única;
- IDs existentes preservados;
- membership ativa + empresa + produto + role + capability;
- admin/C-Level não recebe wildcard implícito;
- step-up framework para ação crítica, sem alterar silenciosamente o login normal;
- acesso privilegiado possui owner, finalidade, validade e revisão;
- joiner/mover/leaver revoga acessos, grants, sessions e tools;
- sessão, callback, reset, logout e deep links atuais não sofrem regressão.

## 4. Banco, RLS, grants e RPCs

### 4.1 SECURITY DEFINER

Para cada função:

- owner conhecido;
- `search_path` fixo;
- `REVOKE EXECUTE FROM PUBLIC, anon, authenticated` por padrão;
- grant explícito à role necessária;
- auth/user/empresa/capability validados internamente;
- sem SQL dinâmico inseguro;
- audit para ação privilegiada;
- teste negativo anon/auth/cross-tenant.

### 4.2 Tabelas private

Não aplicar RLS cegamente. Para cada tabela, provar:

- exposição à Data API;
- grants;
- acesso por RPC/Function;
- owner e propósito;
- tenant/product scope;
- necessidade de RLS, view segura ou isolamento por role.

O critério é **zero acesso não autorizado comprovado**, não “todas têm RLS” sem contexto.

### 4.3 Commands

- UI não grava diretamente domínios sensíveis;
- command server-side possui context, capability, policy, idempotency, transaction, event e receipt;
- C-Level não bypassa Policy Arbiter;
- autoaprovação proibida;
- Exceção de escopo autorizada pelo titular em 2026-10-11: exclusivamente no command `patient.principal.bind`, o ator C-Level pode aprovar a associação da sua própria identidade canônica a um principal paciente distinto e sem privilégios. A exceção exige opt-in explícito na confirmação, capability `org.manage` e membership ativos na empresa, motivo auditável, fingerprint vigente e recibo que identifique a autoaprovação. A decisão cria apenas `PENDING`; a ativação exige prova OTP nativa recente e todos os gates do vínculo. O principal paciente não pode aprovar, e a exceção não cobre terceiros, permissões, pagamentos, descontos, promoções de release ou outros commands. Esta autorização permite implementação e testes; não comprova publicação ou associação em produção.
- hard delete proibido para entidade referenciada.

## 5. Segredos e credenciais

- secret store/cofre é único local permitido;
- frontend recebe apenas `configured/missing/expired/reauth_required`;
- zero plaintext em tabela pública, URL, log, trace, prompt ou artifact;
- owner, provider, scope, created/rotated/expiry/revoked;
- rotação e reauth como workflow;
- CI/secret scan bloqueia regressão;
- credencial presente não equivale a GO.

## 6. Webhooks e integrações

- segredo somente em header/assinatura, nunca query string;
- HMAC/assinatura conforme provider;
- timestamp e tolerância;
- nonce/event ID/replay protection;
- dedupe;
- rate limiting por IP+rota+account/tenant;
- payload minimizado e schema-validado;
- fetch-after-event para provider não confiável;
- `UNKNOWN` vai para reconciliation/DLQ;
- nenhum blind retry de efeito sensível;
- circuit breaker e kill switch;
- logs sem payload sensível.

## 7. MCP e agents

- OAuth/scoped token ou identidade server-side comprovável;
- audiência e tenant resolvidos;
- capabilities revalidadas por tool call;
- tools desconhecidas denied;
- SQL/provider genérico proibido;
- prompt/tool output tratado como input não confiável;
- injection não amplia privilégio;
- budgets, deadline, retry, hops e cycle detection;
- audit/correlation/reason code;
- agent version fixa durante a execução;
- agente retired não executa;
- nenhum service role como identidade final.

## 8. Privacy e dados de saúde

- classificação de dados por domínio e sensibilidade;
- minimização e purpose binding;
- consent ledger e suppression multicanal;
- dados clínicos separados de CRM, scoring e mídia;
- transcript textual conforme retenção aprovada;
- áudio bruto não persistido pela EVA;
- redaction em traces/handoffs;
- Data Subject Requests, exportação, correção e purge governados;
- legal hold bloqueia purge;
- Notion não recebe dado clínico bruto por default.

## 9. Aplicação web

- CSP sem `unsafe-eval` em produção e com nonce/hash quando possível;
- XSS/HTML sanitization;
- CSRF para comandos baseados em cookie quando aplicável;
- CORS allowlist mínima;
- headers de segurança;
- uploads com MIME, tamanho, scan, storage privado e signed URL curta;
- arquivos confidenciais nunca protegidos só por PIN/JS;
- acessibilidade não pode remover confirmação de ação destrutiva;
- erros sanitizados e correlation ID.

## 10. Infraestrutura e supply chain

- containers non-root;
- filesystem read-only quando possível;
- `no-new-privileges` e `cap_drop`;
- rede segmentada por trust boundary;
- Docker socket não montado sem necessidade;
- CPU/memory/pids limits;
- TLS e proxy routes inventariados;
- worktree imutável por SHA;
- web+scheduler no mesmo SHA;
- SBOM, provenance, dependency audit e secret scan;
- branch protection/environment approval;
- workflows one-off/legados arquivados ou impossibilitados de deploy;
- backup/PITR, RPO/RTO e restore evidence.

## 11. Security Center funcional

Rota `/governanca/seguranca` com tabs:

```text
posture
access
rls-grants-rpcs
secrets
webhooks
vulnerabilities
infrastructure
privacy-retention
backup-restore
incidents
```

Ações permitidas por capability:

- iniciar/revisar access review;
- solicitar revoke/rotation/reauth;
- abrir finding/incident;
- aplicar kill switch;
- revisar evidence;
- aprovar exception com validade;
- executar smoke read-only;
- gerar pacote de auditoria.

A UI não mostra segredos e não faz correção perigosa diretamente; usa commands, approvals e runbooks.

## 12. Incident response

Estados:

```text
DETECTED → TRIAGED → CONTAINED → ERADICATING → RECOVERING
→ MONITORING → CLOSED → POSTMORTEM
```

Severidades SEV0–SEV3, owner, timeline, impact, affected tenants/products, kill switches, evidence, communications, RPO/RTO e postmortem actions.

## 13. Testes obrigatórios

- anon/authenticated cannot execute privileged RPC without grant;
- cross-tenant/product denied;
- C-Level cannot bypass policy;
- service role rejected as end-user identity;
- query-string secret rejected;
- invalid/replayed webhook denied;
- secret never appears in API/UI/log/trace;
- upload type/size/private access enforced;
- CSP/security headers verified;
- agent/tool injection cannot escalate;
- disabled/retired agent denied;
- legal hold blocks purge;
- restore synthetic harness and evidence;
- release drift fails gate;
- no stale workflow can deploy legacy authority;
- container/network posture checked;
- DSR/export/purge respect scope and audit.

## 14. Definition of Done

```text
identity/access review
+ least privilege DB/RPC
+ command boundary
+ secret lifecycle
+ secure webhooks
+ MCP/agent trust
+ privacy classification
+ web/app controls
+ infrastructure/supply chain
+ incident/restore
+ Security Center
+ automated negatives/evidence
```

Nenhuma funcionalidade pode ser declarada pronta se o caminho feliz funciona, mas o caminho não autorizado, concorrente, repetido ou degradado não foi testado.
