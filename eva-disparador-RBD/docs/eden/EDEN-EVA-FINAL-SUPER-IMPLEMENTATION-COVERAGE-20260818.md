---
id: EDEN-EVA-FINAL-SUPER-IMPLEMENTATION-COVERAGE-20260818
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-ONE-SUPER-EXECUTION-MAX-20260817
owner: Eden / Terra
priority: P0_MAXIMUM_EXECUTION
exclude_test_environment_from_scope_audit: true
completeness_over_time_target: true
---

# EVA — Fechamento final de cobertura da Super Implementação

## 1. Objetivo

Fechar toda lacuna funcional/operacional da EVA que ainda possa ser implementada ou integrada na Única Super Execução Máxima, sem usar ambiente de testes/homologação como item de escopo.

A regra é:

```text
TODO SOFTWARE/CONTROL/OBSERVABILITY/WIRING QUE PODE SER FEITO AGORA -> IN_SCOPE
ATIVAÇÃO QUE DEPENDE DE CREDENCIAL/PROVIDER/DINHEIRO/NÚMERO/DNS/GO EXTERNO -> EXTERNAL_GATE, MAS O CÓDIGO E A TELA ENTRAM AGORA
```

## 2. Correção obrigatória de MCP

As referências antigas que colocam ChatGPT e Codex como `default_off` estão superseded.

Alvos obrigatórios da Super Implementação:

```text
EVA_MCP_INTERNAL = LIVE_HEALTHY_TARGET
EVA_MCP_NOTION = LIVE_GOVERNED_TARGET
EVA_MCP_CHATGPT = LIVE_GOVERNED_TARGET
EVA_MCP_CODEX = LIVE_GOVERNED_TARGET
GENERIC_UNKNOWN_MCP = DEFAULT_DENY
```

Notion usa o workspace Yatta já autenticado. ChatGPT/Codex devem usar a operação/conta Yatta vigente e provar handshake/smoke antes de exibir `FUNCIONANDO`.

## 3. Central de Integrações universal

A Super Implementação deve promover `/integracoes` como superfície canônica para TODAS as integrações, não apenas MCP/Notion.

Cards/abas mínimas:

- EVA MCP;
- Notion;
- ChatGPT;
- Codex;
- ElevenLabs;
- Salvy;
- WhatsApp/Evolution;
- Email;
- ERP/external business systems;
- Asaas/Pix/finance providers;
- Telefonia/SIP/Twilio;
- MobiPedidos external runtime quando configurado;
- futuros providers registrados.

Cada integração deve expor:

- `HEALTHY | DEGRADED | DOWN | DISABLED | EXTERNAL_AUTH_PENDING | EXTERNAL_GATE`;
- liveness/readiness separados;
- owner/tenant/product scope;
- versão/SHA quando aplicável;
- credencial presente/ausente sem revelar segredo;
- último handshake/health;
- última chamada sanitizada;
- latência/erro/circuit breaker;
- rate/cost budgets;
- tools/capabilities quando MCP;
- queue/DLQ/reconciliation quando assíncrona;
- kill switch;
- teste read-only;
- reason code/explain why.

A UI nunca pode mostrar `FUNCIONANDO` sem health real.

## 4. Itens que devem ser incorporados agora para eliminar lacunas reais

### 4.1 MCP ChatGPT/Codex runtime live-governed

- registrar clientes ChatGPT e Codex no MCP Client Registry;
- autenticação/handshake da conta Yatta;
- tool discovery/allowlist;
- Agent Registry/capability/tenant/product binding;
- audit/correlation/receipt;
- timeout/retry/circuit/kill switch;
- smoke real;
- status em Integrações.

### 4.2 Provider/Integration Control Plane comum

Não criar health/gates isolados por provider. Reutilizar Effect Registry + Incident Registry + Integration Registry/read model único para:

- status;
- ownership;
- secrets readiness;
- kill switches;
- canary/read-only smoke state;
- circuit state;
- last receipt/error;
- external gate reason.

### 4.3 Legacy authority retirement plan no mesmo runtime

A Super Implementação deve incluir inventário e desativação lógica/redirect/deny dos entrypoints que se tornarem concorrentes após a promoção de:

- dispatch single-authority;
- MCP Control Plane;
- Finance V11 ledger único;
- Supabase identity única;
- Academy interna;
- product authority.

Não apagar evidência histórica; remover apenas autoridade concorrente comprovadamente superseded.

### 4.4 Retention/Purge enforcement runtime

Além de política/harness, incluir scheduler/command idempotente e auditável para retenção/purge das classes de dados já definidas, com:

- legal hold;
- tenant/product scope;
- dry-run;
- maker-checker quando sensível;
- receipt/audit;
- fail-closed;
- nenhuma remoção clínica/compliance fora da política aprovada.

### 4.5 Secrets/credentials lifecycle operacional

Sem expor segredo na UI, incluir estado operacional para:

- owner;
- provider;
- scope;
- last rotated/expiry when known;
- missing/expired/revoked;
- reauth required;
- rotation required;
- secret-store reference only;
- zero plaintext em frontend/log/trace.

### 4.6 Release/feature/effect activation governance

Unificar em control plane:

```text
CODE_READY
-> CONFIG_READY
-> HEALTHY
-> CANARY_READY
-> GO_APPROVED
-> LIVE
-> DEGRADED/DISABLED
```

Nenhum provider deve saltar estados apenas porque uma secret existe.

## 5. Itens já dentro e que NÃO precisam de novo projeto

Já estão no escopo máximo e devem apenas ser promovidos/reconciliados:

- Identity/Supabase single authority;
- role/capability/product/company/RLS;
- CRM/Seller/Governance;
- Academy interna;
- Clinic/Patient identity;
- Policy Arbiter;
- Knowledge/Offer/Brand Registries;
- Agent Registry;
- Orquestra;
- Dispatch single-authority;
- Voice/ElevenLabs STT/TTS/voice reply code;
- Finance V11/Treasury/Wallet;
- RH;
- Franquias;
- BI;
- Licitações;
- C-Level notifications;
- North Star/Anomaly/Data Quality/Capacity;
- Incident/Restore/Purge contract+harness;
- Race/load/cycle protections;
- Customer Lifecycle;
- Partner/Channel Governance;
- Multiproduct foundation;
- MobiMedical/Freemobi/MobiPedidos registry;
- Notion MCP + governed sync;
- MCP Control Plane.

## 6. Itens que entram em engenharia agora, mas ativação real continua external-gated

Esses itens NÃO devem ser classificados como falta de desenvolvimento depois da Super Implementação:

- ElevenLabs Agents live;
- ElevenLabs realtime/telephony;
- SIP/Twilio/phone numbers;
- Salvy real number/provider activation;
- WhatsApp real/massivo;
- email real;
- external ERP writes;
- Asaas/Pix real;
- payout/withdrawal/anticipation real;
- finance_posting real;
- sales_commission effect real;
- MobiPedidos DNS/deploy/external runtime;
- Freemobi commercial activation;
- C-Level dedicated external channel.

Para cada um, código/boundary/health/UI/gates devem entrar agora. O que fica depois é apenas credencial, homologação do provider, número, DNS, dinheiro, canário ou GO explícito.

## 7. MFA

MFA readiness permanece dentro; ativação MFA NÃO é automática nesta Super Implementação porque alterar o fluxo de autenticação contradiz a invariante de preservar o SSO atual.

Se a direção quiser MFA live, deve ser decisão separada de produto/segurança com teste de não-regressão do login atual. Isso não é ambiente de homologação; é uma mudança deliberada de autenticação.

## 8. O que realmente pode permanecer fora sem representar lacuna da EVA

Excluindo ambiente de testes/homologação, só podem permanecer fora da Super Implementação:

1. ações que literalmente exigem autorização/credencial em conta externa;
2. compra/provisionamento de número/SIP/linha;
3. homologação bancária/provider e movimentação de dinheiro real;
4. DNS/deploy em infraestrutura externa de produto;
5. decisões comerciais de ativar Freemobi/MobiPedidos;
6. GO de disparo massivo/campanha real;
7. MFA live enquanto a decisão de alterar o login não for tomada.

Todo o restante deve ser tratado como `IN_SCOPE_NOW` ou `CODE_READY_EXTERNAL_GATE`, nunca como backlog funcional indefinido.

## 9. Definition of Done de cobertura

A Super Implementação só pode declarar cobertura máxima quando:

```text
MCP interno + Notion + ChatGPT + Codex = health/smoke real
Central de Integrações = runtime-backed, sem status fake
cada provider conhecido = registry + health + gate + kill switch + reason code
nenhuma autoridade legada concorrente permanece ativa sem justificativa
retention/purge = enforcement idempotente/auditável
secrets lifecycle = estado operacional sem plaintext
activation lifecycle = máquina-legível
external-only items = claramente classificados por motivo externo
```
