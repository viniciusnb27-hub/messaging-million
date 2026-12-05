# EVA / ÉDEN — PLANOS DE RELEASE INDEPENDENTES — 2026-08-19

Status: CANÔNICO
Owner: Éden / C-Level
Branch de materialização atual: `prep/eva-full-eden-under10-20260818`

## Regra central

A EVA passa a evoluir por três planos de release independentes e reconciliáveis. Nenhum plano pode fingir que outro está pronto.

### Plano A — FRONTEND / UI

Objetivo: publicar navegação, hubs, workspaces, páginas, dashboards e UX antes da ativação completa de cada backend.

Pode:

- publicar a nova navegação;
- publicar todas as telas materializadas;
- mostrar estados `configuração pendente`, `capability indisponível` ou `aguardando ativação`;
- consumir apenas autoridades já existentes e compatíveis;
- manter login/SSO Supabase exatamente como está.

Não pode:

- inventar dados ou capabilities;
- habilitar efeito externo por existir botão/tela;
- alterar schema, Edge Functions ou scheduler implicitamente;
- declarar módulo funcional se o backend correspondente não estiver ativo.

Regra de UX: uma tela pode existir antes da capability; a capability nunca pode fingir que existe.

### Plano B — BACKEND SUBSTRATE

Objetivo: instalar estrutura técnica necessária sem liberar efeitos reais.

Inclui:

- migrations revisadas e backward-compatible;
- tabelas, views, RLS, RPCs e read models;
- Edge Functions;
- contratos de capability;
- filas e infraestrutura interna;
- observabilidade e auditoria.

Pode ser instalado antes da ativação comercial/operacional quando:

- replay local e pgTAP do delta estiverem verdes;
- migration for reconciliada com produção;
- nenhuma migration destrutiva ou irreversível estiver sem plano explícito;
- Edge Function puder existir com provider/effect gate OFF;
- schema antigo e frontend atual continuarem compatíveis;
- `external_effects=false` continuar verdadeiro.

Instalar backend substrate NÃO significa ativar o módulo.

### Plano C — ACTIVATION

Objetivo: ligar capability, integração ou efeito real módulo por módulo.

Exemplos:

- WhatsApp/dispatch;
- Salvy;
- email;
- voz/ElevenLabs;
- campanhas;
- ERP;
- finance_posting;
- sales_commission;
- pagamentos;
- automações com escrita;
- MCP mutável;
- provider calls;
- scheduler jobs novos.

Activation exige GO explícito, capability/gate correspondente, smoke dirigido e rollback conhecido.

## Estados canônicos por módulo

Cada módulo deve expor um destes estados:

- `UI_AVAILABLE_BACKEND_PENDING`
- `BACKEND_READY_EFFECTS_OFF`
- `READY_FOR_ACTIVATION`
- `ACTIVE_GOVERNED`
- `SUSPENDED`
- `BLOCKED`

A UI deve renderizar o estado real e nunca promover automaticamente entre estados.

## Ordem recomendada para a PR #156

1. Publicar `Plano A` para permitir revisão da EVA nova inteira.
2. Reconciliar e instalar `Plano B` por domínios independentes, priorizando componentes backward-compatible.
3. Manter todos os efeitos externos OFF.
4. Finalizar certificação/seal da PR #156 no SHA final.
5. Liberar `Plano C` módulo por módulo com GO explícito.

## Separação operacional permanente

A partir desta decisão:

- frontend e backend são deployables independentes;
- migrations não são efeito colateral de deploy frontend;
- Edge Functions não são efeito colateral de deploy frontend;
- scheduler não é efeito colateral de deploy frontend;
- ativação de provider não é efeito colateral de deploy backend;
- todo deploy registra SHA exato e plano (`FRONTEND`, `BACKEND_SUBSTRATE` ou `ACTIVATION`).

## Regras de produção

- produção nunca é usada como substituto de `db reset + pgTAP`;
- migrations sempre têm dry-run/reconciliação antes do apply;
- Edge Functions são deployadas sem pruning de funções remotas não relacionadas;
- backend substrate deve permanecer fail-closed;
- `EXTERNAL_EFFECTS=false` continua sendo a postura padrão até GO específico;
- rollback de frontend e rollback/compensação de backend permanecem separados.

## Próxima arquitetura de desenvolvimento

Todo novo projeto da EVA deve nascer com três colunas no Éden:

1. `frontend_delta`
2. `backend_substrate_delta`
3. `activation_delta`

Isso permite planejar novas mudanças enquanto módulos anteriores ainda aguardam configuração, sem perder rastreabilidade ou segurança.
