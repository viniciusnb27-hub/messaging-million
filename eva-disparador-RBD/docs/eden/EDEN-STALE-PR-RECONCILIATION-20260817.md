---
id: EDEN-STALE-PR-RECONCILIATION-20260817
status: ACTIVE_RECONCILIATION_REGISTER
owner: Eden / Terra
baseline_sha: a3081052f27a68998c3cc475b42bf6e3e0a8f093
rule: NO_DIRECT_MERGE_FROM_STALE_BRANCH
---

# EVA — reconciliação de PRs antigas

## 1. Regra obrigatória

Nenhuma PR criada sobre baseline anterior ao `main` atual deve ser mesclada diretamente apenas porque contém planejamento ou código aparentemente pronto.

Para cada PR antiga:

1. registrar base/head e estado atual;
2. executar delta scan contra a `main`;
3. classificar arquivos individualmente;
4. portar somente o que continuar superior e compatível;
5. recriar testes contra contratos atuais;
6. fechar ou arquivar a PR original com comentário apontando para a substituta.

Classificações permitidas:

- `PORT_SELECTIVELY` — há código/contrato útil, mas exige portabilidade;
- `REFERENCE_ONLY` — serve para regra de negócio, naming ou teste, não para merge;
- `SUPERSEDED` — o resultado já existe em implementação mais nova;
- `CURRENT_BETTER_THAN_LEGACY` — a `main` atual é tecnicamente superior;
- `BLOCKED_PENDING_EVIDENCE` — não pode ser decidido sem inventário/runtime;
- `CLOSE_AFTER_HARVEST` — deve fechar após copiar os artefatos úteis;
- `KEEP_AS_AUDIT_HISTORY` — preservar para rastreabilidade, fora da fila atual.

## 2. Matriz prioritária

|                             PR | Tema                                    | Estado observado                           | Classificação                            | Ação recomendada                                                                                                                                                                              |
| -----------------------------: | --------------------------------------- | ------------------------------------------ | ---------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
|                           #125 | Orquestrador M0 fake/shadow             | aberta, draft, base antiga, 63 commits     | `PORT_SELECTIVELY`                       | Criar branch nova da `main`; portar núcleo, testes e specs. Não trazer workflow diagnóstico temporário. Corrigir nomes que acionaram secret scan e rerodar CI. Fechar após M0 atual integrar. |
|                           #107 | EVA Voice/ElevenLabs — 330 aceleradores | aberta, draft, documental, base antiga     | `REFERENCE_ONLY` + `CLOSE_AFTER_HARVEST` | Usar launch pack, interfaces, testes e stop conditions como especificação. Implementar M1 sobre o inbound atual; não mesclar 45 commits documentais.                                          |
|                           #113 | Financeiro — blueprint/UX               | aberta, draft, planejamento                | `SUPERSEDED_PARTIALLY`                   | Centro de comando, ERP e várias telas já foram publicados por #133/#135. Harvest apenas requisitos ainda faltantes: mobile, estados, conciliação e UX dedicada. Depois fechar.                |
|                           #121 | Financeiro — acceleration pack          | aberta, draft, patches/rehearsal           | `SUPERSEDED_PARTIALLY`                   | Não aplicar patches antigos. Reaproveitar somente registry, fixtures, testes negativos e cut-line que ainda coincidirem com o `main`. Fechar após reconciliação.                              |
|                           #126 | Release/VPS identity gate               | aberta, draft, docs                        | `SUPERSEDED`                             | O bloqueio de host pinado foi tratado por #127 e releases posteriores. Preservar como histórico e fechar; não recolocar estado “release bloqueada” no Éden ativo.                             |
|                            #75 | Login Supabase + Academy interna        | aberta, draft, base antiga e não mergeável | `PORT_SELECTIVELY`                       | A parte de login foi superada pelo fluxo Supabase direto atual. Harvest somente rota/UX Academy e contratos RPC; reescrever guards conforme V11 atual.                                        |
|                            #77 | Importação histórica Academy            | aberta, draft, base antiga e não mergeável | `PORT_SELECTIVELY_BLOCKED`               | Preservar contrato de checksum, destino descartável e fail-closed. Revalidar foundation fingerprint e artefato antes de portar scripts. Nunca executar contra produção.                       |
| PRs antigas Academy foundation | schema/RLS/import                       | baselines anteriores                       | `REFERENCE_ONLY`                         | Comparar migrations/RPCs com schema atual, reconstruir forward-only e testar em restore descartável.                                                                                          |
| PRs Goals/Franchise anteriores | telas V11                               | baselines anteriores                       | `CURRENT_BETTER_THAN_LEGACY` na maioria  | A `main` já possui Goals e Franchise Home dedicados. Harvest só teste/regra ausente; não voltar rotas antigas.                                                                                |
|       PRs antigas de login/SSO | Portal/Central, bridges e callbacks     | múltiplas gerações                         | `CURRENT_BETTER_THAN_LEGACY`             | Fluxo normal atual é Supabase direto. Usar branches antigas apenas para mapear callers e compatibilidade; não restaurar Portal-first.                                                         |
|                PR antiga Salvy | integração/provedor                     | anterior à foundation fail-closed          | `REFERENCE_ONLY`                         | Harvest contrato API, tratamento de erro e campos. Provider real deve nascer em branch nova, tenant-scoped, default-off e com kill switch.                                                    |
|         PRs antigas ERP/Paglog | ERP legado                              | histórico                                  | `SUPERSEDED_PERMANENTLY`                 | Não restaurar arquitetura, banco, autenticação ou telas como autoridade. Somente conceitos/código isolado com Feature Supremacy Score.                                                        |

## 3. PR #125 — plano de harvest do Orquestrador

Portar em incrementos pequenos:

1. `types`, contracts e schemas;
2. catálogo de agentes e conhecimento, atualizado para fontes vigentes;
3. classifier, policy engine e router;
4. tool broker fake-only;
5. trace/replay redigidos;
6. T01–T30 e negativos;
7. workflow fake-only final.

Não portar automaticamente:

- `.github/workflows/eva-orchestrator-secret-diagnostic.yml`;
- commits que somente contornam a falha do scanner;
- nomes `key`/`promptKey` em contextos que pareçam segredo sem necessidade;
- wiring no worker vivo;
- qualquer modo `live` ou tool real.

O M0 portado termina em `READY_FOR_SHADOW_REVIEW`. O M1 é outra PR.

## 4. PRs #107, #75 e #77 — plano de harvest Voice/Academy

### Voice

Usar a PR #107 como especificação congelada. Antes de escrever código, comparar:

- `evolution-webhook` atual;
- shared inbound atual;
- contrato fake já presente;
- modelo de mensagem/áudio atual;
- política de retenção e gate tenant.

Resultado permitido no primeiro incremento: `VOICE_M1_FAKE_READY`, sem provider e sem rede.

### Academy

A PR #75 contém uma UX interna e contratos RPC úteis, mas também uma estratégia de login antiga por flags. Portar somente:

- definição do módulo Academy;
- rotas internas;
- telas de progresso próprio/equipe/empresa;
- contratos de RPC e testes de escopo.

Não portar:

- feature flags de auth que já foram substituídas;
- redirects ou Portal recovery que conflitem com o login direto atual;
- leitura direta, service role no browser ou SSO token em URL.

A PR #77 permanece bloqueada até o foundation atual e o artefato histórico serem novamente verificados.

## 5. Financeiro — o que ainda vale nas PRs #113/#121

O motor, a navegação ERP e o centro de comando já existem. O harvest permitido é:

- requisitos mobile Seller/Supervisor;
- estados zero/loading/error/dados;
- filtros e persistência em URL;
- conciliação avançada;
- maker-checker e evidências;
- fixtures imperfeitas;
- matriz perfil×ação;
- testes cross-tenant e de acessibilidade;
- eventual série diária de caixa, se aprovada como novo read model.

Não reaplicar patches de wiring, não recriar shell financeiro e não introduzir ledger paralelo.

## 6. Processo para encerrar a fila antiga

Para cada PR classificada `SUPERSEDED` ou `CLOSE_AFTER_HARVEST`:

1. abrir a substituta a partir da `main`;
2. listar arquivos/decisões portados;
3. listar o que foi descartado e por quê;
4. registrar testes e SHA;
5. comentar na PR antiga com o ID do backlog e a substituta;
6. fechar sem merge.

O objetivo final é que a lista de PRs abertas represente apenas trabalho executável atual, e não todo o histórico de planejamento da EVA.

## 7. Stop conditions

Parar e registrar `NO_GO_WITH_FINDINGS` se:

- a PR antiga altera auth/SSO sem fazer parte do escopo autorizado;
- restaura role wildcard, Portal-first ou ERP antigo;
- remove RLS/capability/tenant gate;
- cria provider, sender, cobrança ou efeito externo;
- depende de migration ausente ou história remota não reconciliada;
- reduz testes ou segurança para facilitar o rebase;
- não é possível provar que a implementação antiga é superior à `main`.
