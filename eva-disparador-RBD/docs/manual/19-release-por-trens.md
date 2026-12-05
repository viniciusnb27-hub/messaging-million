---
titulo: Release por trens (passo a passo)
resumo: Como um trem nasce, é validado e publicado em produção, o que precisa estar escrito em cada etapa e como conferir que deu certo.
icone: route
---

# Release por trens (passo a passo)

Este capítulo é o roteiro **técnico** do que o capítulo [Como a Eva é construída e publicada](como-a-eva-e-construida.md) explica em linguagem simples. Quem publica é a TI (hoje, agentes de IA preparam e o dono autoriza). Quem decide **se** publica é sempre o dono: CI verde não autoriza nada.

## Visão geral

```mermaid
flowchart TD
  A([Dono define o objetivo do trem]) --> B[Frentes em branches separadas]
  B --> C[Um PR de trem junta as frentes]
  C --> D[Escopo registrado em 8 lugares]
  D --> E[CI quality-and-staging verde]
  E --> F[Merge na main: SHA de 40 caracteres]
  F --> G[CI da main verde nesse SHA]
  G --> H[Prévia no workflow de deploy]
  H --> I{Prévia limpa e dono autoriza?}
  I -- não --> B
  I -- sim --> J[Aplicação: migrations, funções, site]
  J --> K[Conferir readyz e releasez]
  K --> L([Atualizar ESTADO-ATUAL])
```

## 1. Como um trem nasce

1. **Baseline.** Escolhe-se o SHA da `main` de onde o trem parte (campo `trainBaseline.sha` do escopo). Tudo que entrou na `main` depois dele e mexe em migration ou função tem que constar no escopo.
2. **Frentes.** Prática atual combinada com o dono: cada frente (um assunto, uma dona) trabalha na própria branch e no próprio worktree, com as checagens locais da área (tipos, padrão, formato, testes da área). A frente **não abre PR**: sobe a branch no fim, e a coordenação junta tudo num **PR de trem**, com um único CI. (O `AGENTS.md` ainda diz "uma tarefa = um PR pequeno"; a diferença está listada na revisão de docs.)
3. **Corte.** Define-se um horário de corte. Quem atrasar pega o próximo trem. O que destrava o objetivo agora vai neste trem; o resto vai no seguinte.
4. **Conferências antes de montar:** colisão de **número de migration** e de arquivos com PRs abertos de outras frentes. A produção só aceita migration com número maior que a última aplicada; por isso cada trem usa uma **faixa** (ex.: Trem 54, faixa `20261101140000` a `20261101199999`) e às vezes uma migration é renumerada.
5. **Nome.** `eva_trem_<número ou tema>_<AAAAMMDD>` (ex.: `eva_trem_54_20261030`, `eva_trem_gf_20261103`, `eva_trem_mobile_20261103`).

## 2. O escopo do trem (o que fica escrito)

O trem tem uma lista fechada, num arquivo em `docs/eden/specs/eva-trem-<nome>-release-<AAAAMMDD>.json`. O que não está na lista **não sai**. Campos principais:

| Campo                                    | Para quê                                                                                                                                                            |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `humanAuthorization.scope.migrations`    | As migrations que podem ser aplicadas                                                                                                                               |
| `humanAuthorization.scope.edgeFunctions` | As Edge Functions que podem ser publicadas                                                                                                                          |
| `humanAuthorization.scope.application`   | Se o site e o agendador sobem junto                                                                                                                                 |
| `productionMutationAuthorized`           | Começa `false`: produção só muda com autorização do dono                                                                                                            |
| `trainBaseline.sha`                      | A `main` de onde o trem parte                                                                                                                                       |
| `trainBaseline.forbiddenMigrations`      | Migrations proibidas neste trem (esperam revisão do dono)                                                                                                           |
| `applyPolicy`                            | Travas: SHA exato da `main`, prévia antes de aplicar, nunca `--include-all`, nunca apagar função remota, nenhuma mudança de secret, agendador, cobrança ou provedor |
| `postDeployChecks`                       | O que conferir depois (ver o item 5)                                                                                                                                |

O escopo é **registrado em vários lugares** para o CI e o deploy concordarem. Ao registrar um trem novo, mexe-se em: `deploy-production.yml` (opção na lista `edge_manifest`, o `case` de validação, o passo que escolhe o manifesto isolado, o passo que roda `check-trem-unico-release-scope.mjs --expected-migrations N` e as variáveis de domínio), no pacote `eva-pr156-backend-substrate-package-20260819.json`, nos scripts `scripts/eden/check-trem-unico-release-scope.mjs` e de reconciliação de migrations, e em dois testes (`eva-trem-unico-release-scope` e `pr156-ephemeral-migration-reconciliation`). Esse espalhamento é um ponto frágil conhecido; ver `docs/backlog-e-melhorias/revisao-docs-20261104.md`.

## 3. Validar

1. **PR de trem verde** no CI `quality-and-staging` (tipos, padrão EVA, testes, migrations num banco descartável, pgTAP, imagem). Local não substitui o CI. Áreas sensíveis (login, portal do paciente, financeiro/Asaas, isolamento por empresa, deploy) pedem revisão humana.
2. **Merge na `main`** (`gh pr merge <n> --merge`). O SHA da `main` é o SHA do release.
3. **CI da `main` verde nesse SHA exato.** O deploy exige isso (`exactMainShaRequired`).
4. Se o runner de CI da VPS perder o job (falha em 10 minutos sem passos), repetir só o que falhou: `gh run rerun <id> --failed`.

## 4. Publicar (só com o pedido do dono)

Workflow **Deploy EVA production release** (`deploy-production.yml`), disparo manual no GitHub, ambiente `production`. Só roda um por vez (grupo `eva-production`). Entradas principais: `release_sha` (40 caracteres), `edge_manifest` (o nome do trem), e as chaves `preview_migrations`, `apply_migrations`, `deploy_edge_functions`, `deploy_application`.

| Etapa       | Como disparar                                                                    | O que acontece                                                                          |
| ----------- | -------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- |
| **Prévia**  | `preview_migrations=true`, todo o resto `false`                                  | Compara as migrations do escopo com a produção e testa sem aplicar                      |
| **Aplicar** | `apply_migrations=true`, `deploy_edge_functions=true`, `deploy_application=true` | Aplica as migrations do escopo, publica as funções do escopo, sobe o site e o agendador |
| Só código   | `deploy_edge_functions` e `deploy_application` sem migrations                    | Para trem sem migration                                                                 |

- Travas permanentes: **nunca** `supabase db push` direto em produção; **nunca** `--include-all`; **nunca** apagar função remota "inesperada" (muitas são webhooks chamados de fora); função só pelo repositório + workflow.
- Duas migrations antigas de CNPJ (`20261001…`) ficam de fora de propósito (divergência conhecida entre repositório e produção).
- Mudar variável do servidor (`runtime.env`) é outro passo, explícito, com escopo próprio. Exemplo: ligar o servidor do app do paciente (`patient_mobile_auth_enable`), seguido de `runtime_recreate` com o mesmo SHA para recarregar.

> [!ATENCAO]
> **Depois de cada trem, reconferir no agendador** (`scheduler.env`): o deploy regrava `OUTBOUND_MESSAGES_ENABLED=false`. Disparos só voltam quando o dono mandar (ver [Chaves e estado dos trens](flags-e-estado-dos-trens.md)).

## 5. Conferir

- `https://crm.yattatecnologia.com/readyz` responde 200 e o cabeçalho `X-EVA-Release` é **igual ao SHA** publicado.
- Portal do paciente: o `/releasez` do domínio do paciente devolve o mesmo SHA, e `/planos`, `/login` e `/api/patient-public/plans` respondem. Os escopos recentes citam `app.mobimedical.com.br`; o ESTADO-ATUAL de 30/10 ainda cita `paciente.yattatecnologia.com`.
- Toda função do escopo está `ACTIVE` com versão acima da anterior.
- **Falso negativo conhecido:** o passo de verificação falha quando uma função do escopo não mudou ("No change found": a versão não sobe). O site e as outras funções ficam publicados. Corrigir o guarda para aceitar o mesmo hash.

## 6. Se deu errado

**Não existe rollback.** O workflow `rollback-production.yml` é só um aviso: produção é **forward-fix**. Corrige-se com um commit novo, valida-se e publica-se um SHA novo. O container anterior fica parado só para emergência de infraestrutura. Chave de função (flag) ligada por engano desliga-se na hora, sem perder dados.

## 7. Depois

- Atualizar `docs/ESTADO-ATUAL.md` (release, SHA, migrations, flags, pendências) no mesmo PR ou logo depois.
- Ligar flags só com pedido do dono no chat, por empresa (canário = MobiMedical), com motivo registrado.
- Não acompanhar CI em loop e não subir carga extra na VPS de produção para ganhar tempo.
