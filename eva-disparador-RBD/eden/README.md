# Éden v2 — fichas da empresa

Esta pasta é a base de conhecimento vigente da Eva. Substitui `docs/eden` (histórico de agosto/2026, que não vale como regra).

- Cada ficha tem 1 página e um cabeçalho fixo (abaixo).
- Só ficha com `status: vigente` vale. Só ficha com `publico: vendedora-ia` vai para a vendedora de WhatsApp.
- Quem aprova: C-Level (Ederson, Daniel ou Michael). Aprovar = aprovar o PR que muda a ficha.
- **Preço de plano vem do banco financeiro**, não das fichas. Se uma ficha e o banco discordarem, vale o banco.
- Decisões ficam em `decisoes.md`, uma linha por decisão.

```
---
id: nome-curto
produto: telemedicina | mobipedidos | freemobi | geral
tipo: produto | preco | regra | roteiro | objecao | compliance | interno
status: rascunho | vigente | substituida
publico: vendedora-ia | humano | interno
aprovado_por: Ederson | Daniel | Michael
vigente_desde: AAAA-MM-DD
substitui: —
---
```

Depois de editar uma ficha, rode `node scripts/eden-v2/build-vendedora.mjs` para atualizar o texto que a vendedora recebe
(`supabase/functions/_shared/eden-vendedora.generated.ts`). O teste `tests/unit/eden-v2-fichas.test.ts` falha se você esquecer.

A vendedora só usa as fichas nos agentes listados no segredo `EVA_EDEN_V2_AGENT_IDS` (ids separados por vírgula). Vazio = desligado.
