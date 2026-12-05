---
id: EDEN-EVA-INTEGRATIONS-CONTROL-CENTER-20260817
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-ONE-SUPER-EXECUTION-MAX-20260817
priority: P0_MAXIMUM_EXECUTION
owner: Eden / Terra
mcp_internal_live_required: true
notion_live_required: true
chatgpt_live_required: true
codex_live_required: true
---

# EVA — Central de Integrações e MCP obrigatório na largada

## Decisão

A Super Implementação deve entregar o MCP da EVA funcionando de verdade na largada, integrado com quatro clientes/conexões obrigatórios:

1. EVA_INTERNAL;
2. NOTION;
3. CHATGPT;
4. CODEX.

MCPs, servidores e tools desconhecidos continuam `DEFAULT_DENY`.

A existência da rota `/mcp` nunca é prova suficiente de funcionamento.

## Conta Notion alvo

A conexão Notion atualmente autenticada no ambiente é:

- workspace/actor: `Yatta Tecnologia`;
- email observado: `yattatecnologia@gmail.com`.

Usar esta conta operacional como alvo da integração, sem criar workspace paralelo.

## Central de Integrações

Criar/elevar a aba `Integrações` como control plane visual da EVA.

Rota alvo: `/integracoes`.

A rota histórica `/connect` deve ser absorvida, redirecionada ou incorporada à nova superfície, sem manter duas telas concorrentes.

### Cards obrigatórios

- MCP EVA;
- Notion;
- ChatGPT;
- Codex;
- ElevenLabs;
- Salvy;
- WhatsApp;
- Email;
- Financeiros externos.

### Card MCP EVA

Mostrar:

- `FUNCIONANDO | DEGRADADO | NAO_FUNCIONANDO`;
- liveness;
- readiness;
- SHA/versão;
- servers registrados;
- clients registrados;
- tools registradas;
- tools permitidas/bloqueadas;
- agentes autorizados;
- latência;
- taxa de erro;
- último sucesso;
- último erro;
- circuit breaker;
- kill switch;
- smoke de diagnóstico.

`FUNCIONANDO` só pode aparecer se liveness + readiness + registries + policy/capability enforcement + smoke dirigido estiverem verdes.

### Card Notion

Mostrar:

- conexão/workspace;
- OAuth/reauth;
- webhook;
- última sincronização inbound/outbound;
- fila e DLQ;
- último erro;
- circuit breaker;
- páginas/databases autorizadas;
- tools descobertas/aprovadas;
- agentes/tenants/produtos autorizados;
- candidate changes pendentes;
- divergências com Éden;
- leitura ligada/desligada;
- escrita ligada/desligada;
- reconciliar;
- teste read-only;
- kill switch.

### Cards ChatGPT e Codex

Mostrar:

- status da conexão ao MCP EVA;
- identidade/conta operacional quando disponível sem expor segredo;
- handshake/autorização;
- última chamada;
- latência;
- último erro;
- tools visíveis;
- scopes/capabilities;
- circuit state;
- botão de smoke/read-only;
- kill switch por client.

## Notion como parte da EVA

Notion permanece superfície operacional e de conhecimento; o Éden/GitHub continua autoridade canônica.

Mudanças operacionais permitidas podem sincronizar automaticamente conforme policy.

Mudanças que tentem alterar preço, comissão, segurança, produto, financeiro, identidade, tenant/capability, consentimento, privacidade ou regra de negócio viram `CANDIDATE_CHANGE` e nunca sobrescrevem silenciosamente o Éden.

## Definition of Done MCP

A Super Implementação não termina com MCP em estado `CODE_READY`.

Ela deve buscar:

```text
EVA_MCP_INTERNAL_LIVE_HEALTHY
EVA_MCP_NOTION_LIVE_GOVERNED
EVA_MCP_CHATGPT_LIVE_GOVERNED
EVA_MCP_CODEX_LIVE_GOVERNED
EVA_INTEGRATIONS_CONTROL_CENTER_READY
```

Se um provider exigir consentimento OAuth externo que não possa ser concluído automaticamente, registrar exatamente qual handshake externo falta. Não chamar de `LIVE_HEALTHY` até o handshake real passar.

## Segurança

- secrets server-only;
- zero segredo na UI/log/trace;
- default-deny para server/tool/client desconhecido;
- nenhuma ferramenta SQL genérica;
- nenhuma ferramenta provider genérica;
- tenant/product/agent/capability obrigatórios;
- Policy Arbiter obrigatório para ações sensíveis;
- timeout/retry/deadline/circuit/cycle;
- audit/correlation/receipt;
- prompt/tool injection não amplia privilégio;
- kill switch imediato.
