---
id: EDEN-CI-QUALITY-STORM-REMEDIATION-20260818
status: APPROVED_EXECUTION_PACKAGE
owner: Eden / Terra
priority: P0_CI_GOVERNANCE
created_at: 2026-08-18
machine_contract: docs/eden/specs/eva-ci-quality-storm-remediation-20260818.yaml
runner: scripts/eden/eva-ci-quality-storm-remediation.sh
repair_workflow: .github/workflows/eden-ci-format-repair.yml
quality_workflow: .github/workflows/ci.yml
external_effects: FORBIDDEN
---

# Éden — correção da falha `quality-and-staging` e contenção da tempestade de e-mails

## 1. Diagnóstico confirmado

O workflow `quality-and-staging` estava sendo executado a cada `push` na `main`. A etapa `bun run format:check` encerrava o job com código 1 porque o Prettier encontrou arquivos do Éden e do `docs/eva-production-source-of-truth.md` fora do padrão.

Como novos microcommits continuavam chegando à `main`, cada commit iniciava uma nova execução e gerava um novo alerta de falha. O `deploy-staging` aparecia como `Skipped` por desenho e não constituía uma segunda falha.

Evidência observada:

- workflow: `quality-and-staging`;
- run confirmado: `32099263272`;
- commit observado: `e7f383460e75fb28a1c39c4961aa6ab9aa7e69d8`;
- etapa bloqueadora: `bun run format:check`;
- resultado observado: 39 arquivos com divergência de estilo;
- efeito: typecheck, lint, testes, pgTAP, build, E2E, varredura de segredos e auditoria de dependências não eram alcançados.

A primeira execução do reparo automático foi comprovada pelo commit:

```text
223ed94f8c3ab8e82df83ff329a66e9eb6db5658
style(eden): normalize canonical formatting [eden-ci-repair]
```

### 1.1 Falha secundária do reparo em estado `no-op`

Depois que o conteúdo canônico ficou formatado, o workflow automático `eden-ci-format-repair` executou sobre o commit `911bffc55db8310b7f0bdcb808e58f831a98ed9c` e encontrou todo o escopo aprovado como `unchanged`.

Mesmo assim, a execução `32104843257` falhou com:

```text
NO_GO_CI_REMEDIATION_DIFF_OUTSIDE_SCOPE
```

Os caminhos reportados foram:

```text
scripts/portal-source/16ac8b082d21371547baa921b7e74fbd785f3ad6/app/page.tsx
supabase/migrations/20260722061555_cofre_campaign_control.sql
```

O log confirmou que o Prettier havia sido chamado somente para `docs/eden` e `docs/eva-production-source-of-truth.md`. Os dois caminhos externos já apareciam como ruído de normalização de finais de linha no checkout e não foram modificados pelo reparo.

A causa foi o uso de `git diff` global para decidir `no-op` e validar escopo. Esse mecanismo atribuía ao reparo qualquer diferença preexistente do worktree, mesmo quando o escopo aprovado permanecia sem alteração.

## 2. Decisão canônica

A correção entra como controle transversal obrigatório da super implementação.

```text
NÃO DESABILITAR O FORMAT CHECK
NÃO SILENCIAR O ALERTA COMO SUBSTITUTO DA CORREÇÃO
NÃO IGNORAR OS CHECKS POSTERIORES
NÃO FAZER ROLLBACK
NÃO ACIONAR STAGING, PRODUÇÃO OU EFEITOS EXTERNOS
```

A resposta correta é um forward fix que:

1. normaliza os arquivos canônicos;
2. valida novamente o repositório inteiro;
3. cancela execuções obsoletas da mesma branch ou PR;
4. mantém apenas a execução mais recente como fonte de verdade;
5. bloqueia a super implementação enquanto o repositório continuar fora do padrão;
6. repete o reparo automaticamente em toda futura alteração canônica do Éden;
7. trata um escopo já formatado como `no-op` bem-sucedido, sem confundir ruído preexistente externo com saída do reparo.

## 3. Implementação pronta

### 3.1 Contenção das execuções redundantes

`.github/workflows/ci.yml` usa `concurrency` com `cancel-in-progress: true`, agrupado por workflow e branch ou pull request.

Resultado esperado:

- uma nova execução cancela a anterior da mesma linha de trabalho;
- commits rápidos não mantêm dezenas de jobs obsoletos ativos;
- a execução mais recente permanece como autoridade;
- o consumo de Actions e a repetição de alertas caem imediatamente.

### 3.2 Reparo contínuo e limitado de formatação

`.github/workflows/eden-ci-format-repair.yml` executa escrita automática somente em:

```text
docs/eden
docs/eva-production-source-of-truth.md
```

`AGENTS.md`, os workflows e os runners permanecem governados e são validados pelo check global, mas não são regravados pelo bot. Isso reduz o privilégio do reparo e evita depender de permissão para um GitHub App alterar arquivos de workflow.

O workflow é disparado automaticamente em toda alteração da `main` que toque:

```text
docs/eden/**
docs/eva-production-source-of-truth.md
.github/workflows/eden-ci-format-repair.yml
```

Também permanece disponível por `workflow_dispatch` com a confirmação explícita `REPAIR_FORMATTING`.

Para impedir recursão:

- commits produzidos por `github-actions[bot]` não executam uma nova escrita;
- commits com o marcador `[eden-ci-repair]` não executam uma nova escrita;
- um novo push cancela um reparo anterior ainda obsoleto;
- somente o head mais recente da `main` pode produzir o forward fix.

O workflow:

1. instala dependências com lockfile congelado, inclusive no gate superior do Éden;
2. valida o contrato do Éden;
3. executa o Prettier somente no escopo automático aprovado;
4. registra um fingerprint binário das diferenças externas antes e depois do Prettier;
5. falha somente quando o reparo cria ou modifica uma diferença externa em relação ao baseline;
6. executa `git diff --check` somente no escopo aprovado;
7. executa `bun run format:check` no repositório inteiro;
8. usa o diff do próprio escopo para decidir entre `no-op` e commit;
9. refaz o reparo sobre o head mais recente quando a `main` avançar durante a execução;
10. tenta o push de forma limitada por até oito rodadas, sem force push;
11. cria um único commit de forward fix apenas se houver diferença no escopo aprovado;
12. não executa deploy nem integração externa.

### 3.3 Semântica de `no-op` segura

O reparo passa a separar três situações:

```text
ESCOPO FORMATADO + NENHUMA MUDANÇA NO ESCOPO
→ sucesso sem commit

MUDANÇA DE FORMATAÇÃO SOMENTE NO ESCOPO
→ commit único de forward fix

NOVA MUDANÇA EXTERNA CRIADA DURANTE O PRETTIER
→ fail-closed e NO_GO
```

Diferença externa que já existia antes do comando não é apagada, encoberta nem atribuída ao reparo. Ela é preservada no fingerprint de baseline e continua disponível para investigação própria.

### 3.4 Runner canônico

```bash
bash scripts/eden/eva-ci-quality-storm-remediation.sh contract
bash scripts/eden/eva-ci-quality-storm-remediation.sh check
bash scripts/eden/eva-ci-quality-storm-remediation.sh apply
```

- `contract`: valida wiring, governança, gatilho contínuo, proteção contra recursão, decisão scoped `no-op` e integração com a super implementação;
- `check`: valida o format check sem escrever;
- `apply`: normaliza o escopo aprovado, preserva o baseline externo e só conclui se o check global ficar verde.

### 3.5 Gate da super implementação

O manifesto superior e o runner superior tratam este pacote como obrigatório.

Nenhum `launch` da implementação final pode prosseguir quando:

```text
FORMAT_CHECK != PASS
CI_REMEDIATION_CONTRACT != PASS
CONTINUOUS_EDEN_FORMAT_GUARD_ACTIVE != TRUE
EDEN_FORMAT_REPAIR_SCOPED_NOOP_SAFE != TRUE
```

## 4. Critérios de aceite

O problema só está fechado quando todos os itens abaixo forem verdadeiros:

- `bun run format:check` passa;
- o job `quality` ultrapassa a etapa de formatação;
- os checks posteriores são efetivamente executados;
- a execução mais recente da `main` não falha por estilo;
- runs obsoletos da mesma branch são cancelados;
- cada futura alteração de documentação canônica do Éden gera reparo ou `no-op` automático;
- escopo já formatado encerra com sucesso sem tentar criar commit;
- ruído externo preexistente não produz falso `NO_GO`;
- nova alteração externa criada durante o reparo continua bloqueando fail-closed;
- o commit do bot não entra em ciclo recursivo;
- nenhum deploy de staging é iniciado por esta correção;
- nenhum WhatsApp, e-mail operacional, ERP, Salvy, fila EVA, cobrança ou efeito financeiro é acionado;
- o pacote permanece referenciado pela autoridade superior da super implementação.

## 5. Stop conditions

Interromper e reportar `NO_GO` quando:

- o fingerprint externo mudar durante a execução do Prettier;
- o reparo criar nova diferença fora do escopo delimitado;
- o format check global continuar falhando após o `apply`;
- o push do commit automático não for autorizado pelo `GITHUB_TOKEN`;
- uma alteração canônica do Éden não acionar o reparo;
- o bot entrar em ciclo de commits;
- surgir falha posterior de typecheck, lint, teste, banco, build, E2E, segredo ou dependência.

Uma falha posterior não invalida esta correção; ela deve ser classificada como o próximo bloqueio real agora exposto.

## 6. Tempo direto acelerado

- contenção e wiring: 3 a 8 minutos;
- normalização automática por alteração: 2 a 8 minutos;
- pipeline completo após o reparo: 10 a 25 minutos.

Estado alvo deste pacote:

```text
EVA_CI_FORMATTING_GREEN_AND_NOTIFICATION_STORM_CONTAINED
+ CONTINUOUS_EDEN_FORMAT_GUARD_ACTIVE
+ EDEN_FORMAT_REPAIR_SCOPED_NOOP_SAFE
```

Esse estado não significa produção pronta nem autorização de GO LIVE.
