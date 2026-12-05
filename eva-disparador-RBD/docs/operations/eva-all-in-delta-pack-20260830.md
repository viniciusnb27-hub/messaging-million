# EVA all-in — Delta Pack local de 2026-08-30

## Identidade

- base reconciliada: `a47b4a21eb77025eb148abb603376964096a5ad1`;
- candidata local reconciliada: `7c289fd9c32c702302f04d7af99d012aca549075`;
- branch isolada: `codex/eva-all-in-main-20260830`;
- política de execução: local somente, sem deploy, migration remota, publicação
  de Function, SSH, provider, campanha ou qualquer efeito externo.

## Delta preparado

- Lead Vault canônico em `/crm/lead-vault`, dentro do `CrmWorkspaceShell`;
- redirect compatível de `/campaigns#lead-vault`;
- front DEMO tipado, presets, filtros, abas, qualidade, amostra e ações inertes;
- `LeadDataClient`, mock, cliente HTTP, gateway same-origin e runtime server-side;
- autorização tenant/C-Level via contexto Supabase, HMAC S2S, allowlist de host,
  limites de body/resposta/filtros, replay cache limitado e timeouts;
- API semântica privada do Intelligence Node e templates de promoção default-OFF;
- tela DEMO de Infraestrutura/LLM e contratos locais de saúde/capacidade;
- coordenador local do Yatta Lab com bloqueios de SHA, risco e produção;
- paridade dos tools read-only do Yatta Lab no catálogo MCP.

## Evidências locais finais

- testes focados de Lead Vault/Infra/Yatta: `14 files / 46 tests` aprovados no SHA reconciliado;
- testes impactados de Voice e integrações governamentais: `12 files / 42 tests` aprovados;
- nova correção de Voice após a reconciliação: `2 files / 4 tests` aprovados;
- endurecimento final Lead Data: `2 files / 11 tests` aprovados;
- TypeScript: aprovado;
- build client, SSR e Nitro: aprovado;
- `git diff --check`: aprovado;
- Business Operating System superior check: aprovado;
- secret reconciliation e format check: aprovados.
- typecheck principal e workers, lint sem erros e build client/SSR/Nitro: aprovados;
- prebuild estático do LLM Node: aprovado (`externalEffects=false`, rede privada).

Warnings de build já existentes sobre diretivas `use client`, importação mista do
Executive Cockpit e tamanho de chunks não impediram o build e não foram ampliados
para mudanças fora do escopo.

## Estado fail-closed

- Lead Vault permanece DEMO na rota; o transporte autenticado ainda não é
  selecionado pela composição da UI;
- `LEAD_DATA_SOURCE_MODE` e `LEAD_DATA_API_MODE` permanecem `OFF` por padrão;
- modos `LEGACY` e `SHADOW` são rejeitados até existirem providers reais;
- adapter PostgreSQL permanece bloqueado até mapeamento de schema e query plans;
- salvar segmento, calcular público exato e criar campanha não produzem ação real;
- a tela de Infra/LLM usa fixtures e não abre SSH nem consulta os VPS.

## Gates restantes para uma janela autorizada

1. reconciliar novamente `origin/main` e o SHA público imediatamente antes da promoção;
2. mapear a cópia read-only e aprovar prepared queries/query plans;
3. provisionar rede privada, secrets e serviço Lead Data default-OFF;
4. ligar transporte autenticado da UI ao gateway e executar smoke tenant/C-Level;
5. mover persistência de segmentos para command/RPC server-side com capability própria;
6. inventariar migrations, Functions/JWT e scheduler remotos;
7. obter PR/CI no mesmo SHA e autorização separada de deploy;
8. após deploy, comprovar `/readyz`, `x-eva-release` e rotas autenticadas;
9. manter campanhas, providers, dispatch, pagamentos e demais efeitos externos fechados.
