---
id: EDEN-EVA-ORCHESTRATOR-UNDER10-CODEX-EXECUTION-PROMPT-20260818
status: EXECUTION_PROMPT
owner: Eden / Terra
source_authority: EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818
hard_ceiling_seconds: 600
external_effects: OFF
---

# Prompt único para o Codex — materializar a Orquestra EVA em menos de 10 minutos

Você está executando uma cápsula selada. Não redesenhe, não redescubra o escopo, não escolha branches por conta própria e não reescreva prompts.

## Objetivo único

```text
materializar a cápsula imutável
→ executar checks dirigidos paralelos
→ normalizar outputs regenerados pelo build
→ refazer e verificar o selo
→ registrar SHA/evidência
→ concluir SALES_AUTONOMY_SHADOW_READY
```

O teto de execução direta é de 600 segundos. O orçamento não autoriza retirar conteúdo ou enfraquecer testes. A suíte completa já deve estar pré-certificada para o mesmo SHA; esta rodada executa somente o delta dirigido.

## Leia somente nesta ordem

1. `AGENTS.md`;
2. `docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md`;
3. `docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json`;
4. `scripts/eden/eva-orchestrator-under10-final.sh`;
5. `scripts/eden/materialize-eva-orchestrator-under10.mjs`;
6. `scripts/eden/normalize-eva-orchestrator-under10-postbuild.sh`;
7. evidência `docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-CI.json`.

Não releia globalmente o repositório. O manifesto já contém as fontes, arquivos, renames, outputs, patches, invariantes e checks.

## Comando obrigatório

```bash
bash scripts/eden/eva-orchestrator-under10-final.sh execute
```

Não substitua esse comando por uma implementação manual e não use o runner histórico como atalho.

## Regras absolutas

- preserve Supabase Auth, login, callback, sessão, redirects e SSO;
- preserve o agente legado `6bffe308-48d7-45d6-84ab-883035fe3231` e o hash `aa500f93f0a92232bad00a53ada8ff2e`;
- não altere o binding de produção;
- não habilite WhatsApp, email, Salvy, voz, Pix, pagamento real, finance posting ou comissão;
- não aplique migration remotamente;
- não faça deploy de Edge Function;
- não use merge global dos PRs #125 ou #146;
- não faça nova análise de prompt;
- não remova evals, policies, tests ou documentação para ganhar tempo;
- não aceite drift;
- não repita efeito `UNKNOWN`;
- auditor permanece sem efeito no cliente;
- apenas um agente customer-facing pode produzir a resposta final por turno.

## Fontes imutáveis

```text
M0:    00985eba6e2d726bb4e4ce44474b956bb8036ef6
M1:    056a1f39a0c577c2a337a52e59588c85bb2d0245
Sales: f0ff4642f3eb60ba6f47087313f22728d81a96de
Base:  4bcf47d84f5764914dba3d8732d50f4482972db1
```

O materializador faz harvest seletivo por arquivo. Não abra ou funda as branches inteiras.

## Paralelismo obrigatório

O runner final já divide:

```text
Lane A → typecheck
Lane B → 66 testes da Orquestra e autonomia comercial
Lane C → build
→ normalização pós-build das rotas MCP
→ selo final
→ 45 evals e package gate
→ gate superior do Éden
```

Não execute duas alterações no mesmo hotspot em paralelo. Toda edição final deve ser produzida pelo materializador ou pelos normalizadores delimitados.

## Evidência final

Registre:

- branch;
- HEAD antes e depois;
- base SHA;
- source SHAs;
- patch SHA-256;
- seal SHA-256;
- duração total em segundos;
- resultados dos três checks paralelos;
- resultado do sales package gate;
- resultado do superior Eden gate;
- `external_effects: false`;
- `legacy_agent_mutated: false`;
- resultado final.

Arquivo alvo:

```text
docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-EXECUTION-20260818.md
```

## Saída autorizada

```text
SALES_AUTONOMY_SHADOW_READY
```

Ou um `NO_GO_*` específico. Nunca force sucesso para cumprir o relógio.

## Depois da execução

Faça um único commit intencional com todos os arquivos materializados e a evidência. Não crie uma sequência de microcommits. Abra ou atualize o PR da cápsula contra `main`.
