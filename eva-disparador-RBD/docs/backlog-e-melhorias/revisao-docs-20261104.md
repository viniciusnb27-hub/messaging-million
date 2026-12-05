# Revisão dos docs vivos contra o código (04/11/2026)

Escopo: `AGENTS.md`, `docs/PADRAO-EVA.md`, `docs/ESTADO-ATUAL.md` e `docs/manual/*`, conferidos contra o código do trem GestorFlow (`eva_trem_gf_20261103`) e contra a `main` (`f27512c74`) quando a coisa só existe lá. `docs/eden` é histórico e só aparece como citação.

**Este arquivo não altera nenhuma regra de trabalho.** `AGENTS.md` e `docs/PADRAO-EVA.md` não foram mexidos: o que está aqui é uma lista com evidência para o dono decidir. Só o manual (`docs/manual`) foi corrigido onde o código dava a resposta sem ambiguidade (marcado como **corrigido no manual**).

Como ler: severidade **alta** = pode levar uma IA ou uma pessoa a agir errado; **média** = confunde; **baixa** = ruído. Cada item tem "o que o doc diz" e "o que o código mostra".

## Decisões que só o dono pode tomar (resumo)

| #   | Pergunta                                                                                                                         | Itens    |
| --- | -------------------------------------------------------------------------------------------------------------------------------- | -------- |
| 1   | "Ninguém manda link de pagamento" ainda vale? A tela do CRM tem botão para mandar.                                               | A01      |
| 2   | `products/super-gestor` ainda está congelado? O trem GestorFlow mexeu nele em 03/11.                                             | A14      |
| 3   | A regra "uma tarefa = um PR pequeno" vale, ou o PR de trem é a regra oficial?                                                    | C01      |
| 4   | Autorização de deploy é sempre por pedido no chat, ou existe autorização permanente ("o dono autorizou", `ESTADO-ATUAL.md:74`)?  | C02      |
| 5   | Apagar o bloco de 25/10 do `ESTADO-ATUAL.md` (ou movê-lo para histórico)?                                                        | O01, O02 |
| 6   | `docs/eden/specs/eva-trem-*.json` é "histórico" (como diz o `AGENTS.md`) ou parte obrigatória do deploy (como o workflow exige)? | A15      |

## 1. O doc afirma, o código contradiz

### A01 | alta | "Ninguém manda link de pagamento" × botão que manda

- Doc: `docs/manual/00-comece-aqui.md:22`, `docs/manual/03-jornada-do-cliente.md:19`, `docs/manual/12-perguntas-frequentes.md:18`. A mesma regra está em `docs/empresa/regras-comerciais.md:15-19`, `docs/empresa/fluxos.md:31` e `docs/empresa/visao-geral.md:35` (fora do escopo desta revisão, mas repetem).
- Código: `src/components/crm/CrmBoard.tsx:306` (botão "Mandar link de pagamento", atrás de `eva.crm_funil_por_papel`); `src/components/crm/LeadFunnelPanel.tsx:40-41`; `src/components/crm/lead-tabs/NativeSalePreparationSection.tsx:258` ("Gerar link de pagamento PIX"); `src/components/crm/lead-tabs/SellerProposalSection.tsx:410`; `src/pages/v11/FranquiaRevendaV11Page.tsx:69`.
- Leitura: ou a regra mudou com o funil por papel (Trem 50) e os docs não acompanharam, ou a tela viola a regra de negócio. **Decisão do dono.** Não alterei o manual.

### A14 | média | `products/super-gestor` "CONGELADO" × trem GestorFlow

- Doc: `AGENTS.md:24` ("CONGELADO (29/10): não mexa nem apague").
- Código: `git log -- products/super-gestor` mostra `648b66e06`, `7c2375e40` e outros de 03/11 (`eva_trem_gf_20261103`); o trem alterou cerca de 50 arquivos ali (por exemplo `supabase/functions/gestor-import/handler.ts`) e o `ESTADO-ATUAL.md` manda usar `deploy/web-gestor.Dockerfile`, que fica dentro de `products/super-gestor`. A regra do `AGENTS.md` precisa dizer se o congelamento acabou.

### A15 | média | `docs/eden` "não é instrução obrigatória" × deploy depende dele

- Doc: `AGENTS.md:23`.
- Código: `.github/workflows/deploy-production.yml` referencia `docs/eden/specs/` 134 vezes (cada trem tem seu `eva-trem-*-release-*.json`, validado por `scripts/eden/check-trem-unico-release-scope.mjs` e por testes). Parte de `docs/eden` é, na prática, entrada obrigatória do deploy.

### A02 | média | Tabela de telas do EVA Flow defasada — **corrigido no manual**

- Doc: `docs/manual/06-eva-flow.md:13-18`. Fonte do menu: `src/lib/eva/c-level-spaces.ts`; rotas ocultas em `src/lib/eva/v11/hidden-workspaces.ts`. Faltavam "Qualidade das conversas", "Aquisição", "Visão do sistema", "Saúde dos sistemas", "Flow e Agentes", "Blacklist da EVA", "Visão da empresa", "Dados da empresa", "Quem fez o quê"; sobravam "Relatórios com IA", "Orçamento", "Dívidas", "Vendas", "Agendamentos", "Segurança", "Rollout" (todas ocultas ou removidas do menu).

### A03 | média | "Produtos → Planos MobiMedical" fora do menu — **corrigido no manual**

- Doc: `docs/manual/01-produtos.md`, `02-mobimedical.md`, `06-eva-flow.md`, `11-o-que-fazer-se.md`.
- Código: `hidden-workspaces.ts:68` (`/produtos/mobimedical/planos` → `/produtos/mobimedical`, "planos moram dentro do produto"). A rota ainda está em `planned-routes.tsx:452`. Não confirmei em que aba da tela do produto os planos aparecem.

### A04 | baixa | `/gestao/academy` virou redirecionamento — **corrigido no manual**

- Doc: `docs/manual/09-academy.md:14`. Código: `planned-routes.tsx:514-519` (leva a `/produtos/academy?ajuste=academy`).

### A05 | baixa | "Contas a receber" não existe no menu — **corrigido no manual**

- Doc: `docs/manual/00-comece-aqui.md:68`, `11-o-que-fazer-se.md:44`. Código: rótulo "Contas" (`/financeiro/operacao/receber`) em `c-level-spaces.ts`.

### A06 | média | PADRAO-EVA manda dar "atalho no Cockpit"; o Cockpit foi unificado

- Doc: `docs/PADRAO-EVA.md:12-13`. Código: `hidden-workspaces.ts` (`"/cockpit": "/dashboard"`, "o Cockpit foi unificado na Visão geral").

### A07 | baixa | Catálogo do design system fora do menu

- Doc: `docs/PADRAO-EVA.md:16` ("catálogo em `/sistema/design-system`, só Diretoria"). Código: `hidden-workspaces.ts:50` oculta o atalho; a rota existe em `planned-routes.tsx:387`.

### A08 | média | PADRAO-EVA diz que a trava do log em português "fica com a frente P1"; ela já existe

- Doc: `docs/PADRAO-EVA.md:34`. Código: `scripts/padrao-eva-check.mjs` (contagem `logSemMensagem`, ~linhas 196-210 e ~545) e `supabase/functions/_shared/failure-log.ts`.

### A09 | média | Data de corte das regras de migration imprecisa

- Doc: `docs/PADRAO-EVA.md:27` e `:61` ("valem a partir de `20261026300000`"). Código: `scripts/padrao-eva-check.mjs:339` (`DESTRUCTIVE_RULES_FROM = "20261031230000"`: comandos destrutivos, `disable row level security` e delimitador `$$` só valem dessa data em diante).

### A10 | baixa | PADRAO-EVA marca como [trava] o que a trava não verifica

- Doc: `docs/PADRAO-EVA.md:25` e `:28`. Código: `checkMigrationSql` (`padrao-eva-check.mjs` ~400-430) confere o formato do nome da flag e a linha `-- dono:`, não o valor OFF; para funções confere o prefixo `eva_`, não `<domínio>_<ação>`. "Nascem OFF" é só revisão humana.

### A11 | média | Manual cita `gpt-4o-mini` como modelo do agente de vendas

- Doc: `docs/manual/10-operacao-e-tecnologia.md:30`. Código: `supabase/functions/_shared/openai-economy.ts:1-5` (padrão `gpt-6-luna`; comentário "O gpt-4o-mini esta descontinuado: nao usar"), mas `src/lib/eva/agentes-unificados.ts:115` ainda usa `gpt-4o-mini` como padrão de tela. O modelo real por agente não foi confirmado; **não alterei**.

### A12 | baixa | Manual 05 diz que o workflow "recusa ligar junto da campanha"

- Doc: `docs/manual/05-whatsapp-e-chips.md:44` e `:55`. Código: `.github/workflows/set-reactive-whatsapp-scheduler.yml` só tem os inputs `agent_replies_enabled` e `whatsapp_campaigns_enabled`, e as linhas 86-87, 124 e 150 regravam `OUTBOUND_MESSAGES_ENABLED=false`: o workflow não liga essa chave.

### A13 | baixa | Termos de Uso "v1" × v3 — **corrigido no manual**

- Doc: `docs/manual/03-jornada-do-cliente.md:18`. Código: `src/lib/patient-terms-of-use.ts:11` (`portal-paciente-termos-v3`).

### A16 | baixa | Comentário do código chama de "flag" o que é variável de ambiente

- `src/lib/patient-host.ts:52` e `src/lib/patient-mobile-server.ts:26` (na `main`) falam em "flag `eva.patient_mobile_auth`". Não existe chave com esse nome no banco; a trava é a variável `EVA_PATIENT_MOBILE_AUTH_ENABLED`, que só o workflow `edge_manifest=patient_mobile_auth_enable` grava. O relatório da frente 8 repetiu o nome errado.

### C04 | alta (ESTADO) | Domínio do portal do paciente — **manual corrigido; ESTADO não**

- Doc: `docs/ESTADO-ATUAL.md:83` manda conferir `https://paciente.yattatecnologia.com/releasez`. O manual 02, 03 e 13 também diziam o domínio antigo (corrigidos).
- Código: `src/lib/patient-host.ts:6` (`EVA_PATIENT_HOST = "app.mobimedical.com.br"`); `deploy-production.yml:3931,3936,3938` e `verify-production-public.yml:59` conferem `app.mobimedical.com.br/releasez`; `supabase/functions/_shared/patient-browser-origins.ts:4-8` mantém o domínio antigo só como alias de transição. A homologação segue em `paciente-homolog.yattatecnologia.com` (`patient-host.ts:12`).

## 2. Regras duplicadas ou em conflito

### C01 | média | "Uma tarefa = uma branch = um PR pequeno" × prática de trem

- Doc: `AGENTS.md:31`, `docs/PADRAO-EVA.md:51`, `docs/manual/10-operacao-e-tecnologia.md:47` e `:58`.
- Prática: merges como `#1030 Trem 54` e `Merge claude/gf-juridico-e28f14 no trem gf`; as frentes sobem branch e a coordenação abre um PR de trem (regra combinada com o dono, hoje só no `CLAUDE.md` global dele e no manual 19). O manual 10 mistura os dois modelos no mesmo capítulo.

### C02 | média | "Nunca faça deploy sem o dono pedir" × "o dono já autorizou"

- Doc A: `AGENTS.md:40`, `docs/PADRAO-EVA.md:37`, `docs/manual/10-operacao-e-tecnologia.md:41` e `:131`.
- Doc B: `docs/ESTADO-ATUAL.md:74` ("pode publicar em produção (ele autorizou)") e `:38` ("pré-autorizou ligar depois do deploy").
- Risco: uma IA que lê o ESTADO pode concluir que deploy está liberado em geral. Falta uma frase única: autorização é por trem e por ação, dada no chat, nunca permanente.

### C03 | baixa | `supabase db push`: regra condicional × regra absoluta

- `AGENTS.md:45` ("nunca em prod antes da reconciliação") × `docs/PADRAO-EVA.md:27`, `docs/manual/10-operacao-e-tecnologia.md:68`, `docs/ESTADO-ATUAL.md:152` e manual 19 ("nunca"). Ninguém diz que a reconciliação (`docs/empresa/reconciliacao-migrations.md`) terminou.

### C05 | baixa | "Éden" tem dois significados

- `docs/manual/16-como-a-eva-e-construida.md:9` (método de construir e publicar) × `docs/manual/13-glossario.md:32`, `docs/manual/00-comece-aqui.md:16` e `AGENTS.md:23` (base de conhecimento / histórico em `docs/eden`).

### C06 | baixa | Três nomes para o portal da diretoria

- `docs/PADRAO-EVA.md:44` ("Diretoria, nunca C-Level") × `docs/ESTADO-ATUAL.md:33` ("alertas do C-level") × manual 06 ("EVA Flow", antes C-Level). O CI só trava texto de tela (`FORBIDDEN_TEXT`), não docs.

### C07 | baixa | A mesma regra de release em sete lugares

- `AGENTS.md:36-51`, `docs/PADRAO-EVA.md` §3 e §5, manual 10, 16 e 19, `docs/ESTADO-ATUAL.md:76-85`, `docs/AI_CONTEXT.md`. Já divergem entre si (C01, C02, C03). Sugestão: `AGENTS.md` com as regras curtas, manual 19 com o passo a passo, o resto só aponta.

### C08 | baixa | Máquina do Supabase: Micro × Medium

- `docs/manual/10-operacao-e-tecnologia.md` ("Hoje: Micro (1 GB)") × `docs/ESTADO-ATUAL.md:140` ("Supabase → Medium hoje após 00h", pendência de 25/10). Tamanho real não consultado.

### C09 | média | Ponte de login do Academy — **corrigido no manual**

- Manual 09 trazia como pendência "ligar `ACADEMY_SSO_ENABLED`"; o `ESTADO-ATUAL.md:34` diz que foi ligado em 29/10 com OK do dono. O manual agora registra "ligada".

### C10 | média | `docs/production-release-runbook.md` contradiz o forward-fix

- O item 8 dos invariantes diz "o web e o agendador anteriores ficam disponíveis para rollback imediato", e o baseline auditado é de 31/07/2026 (`docs/production-release-runbook.md:3-15`, imagem `eva-web:3b1707a3…`). O `AGENTS.md` e o `rollback-production.yml` (bloqueado, "forward fix only") dizem que não existe rollback. O arquivo inteiro é de antes do fluxo de trens.

## 3. Instruções obsoletas

### O01 | alta | ESTADO-ATUAL: "Trem 54 a publicar, sem deploy"

- Doc: `docs/ESTADO-ATUAL.md:11` e `:14`. Código: `cc8ab29d4 Merge #1030: Trem 54` (30/10) é ancestral de `b2f872f23` (31/10); o ESTADO da `main` diz "Produção segue em `b2f872f23` (deploy de 01/11)". As migrations do Trem 54 (`20261101140000`, `20261101150000`) estão contidas em `b2f872f23`.

### O02 | alta | ESTADO-ATUAL guarda ~100 linhas de 25/10 que enganam quem "lê antes de agir"

- Doc: `docs/ESTADO-ATUAL.md:68-172` (o cabeçalho diz "histórico de 25/10", mas o texto segue no presente). `AGENTS.md:15` manda ler o arquivo antes de agir. Itens velhos:
  - `:88` "Em produção hoje (main 770424ad)".
  - `:92-100` "Problema aberto agora (prioridade 1)" (pronto atendimento do dono, apagar sync UNKNOWN).
  - `:102-117` tabela "Frentes em andamento" com PRs #745-#750, "a abrir", "CI rodando".
  - `:124-136` "Regras comerciais de 25/10": "em construção, sem PR" para status da LSX e degustação de 7 dias, mas existe `supabase/migrations/20261026200000_eva_client_status.sql`.
  - `:138-145` pendências do dono de 25/10 (Supabase Medium, Vercel, campanha "Piloto Mobi B2C MEI - Curitiba", DNS).
  - `:154-172` "Como ligar" com "fotografia de 25/10" e "bloqueio de código: envio sem campanha é recusado"; existem `20261025240200_eva_whatsapp_destination_sem_campanha.sql` e `20261031235500_eva_whatsapp_transacional.sql`.
- Além disso há **duas versões** do arquivo: a do trem GF (cabeçalho 30/10, sem o bloco do app mobile) e a da `main` (03/11, com o bloco do PR #1040 que já foi mesclado e diz "aberto, sem deploy"). Quem mesclar os dois trens vai ter conflito neste arquivo.

### O03 | baixa | Cabeçalho do ESTADO com data errada

- `docs/ESTADO-ATUAL.md:1` ("atualizado 30/10/2026") com seção de 03/11 no topo.

### O04 | baixa | Caminho errado do Dockerfile do GestorFlow

- `docs/ESTADO-ATUAL.md:7` cita `deploy/web-gestor.Dockerfile`; o real é `products/super-gestor/deploy/web-gestor.Dockerfile`.

### O05 | média | Manual 06: BI consolidado "depende de 5 migrations que não estão em produção"

- `docs/manual/06-eva-flow.md:71` (PR #638). As migrations foram renumeradas e entraram em 23/10 (`20261023130500_eva_product_registry.sql`, `20261023130600_eva_billing_accounts.sql`). Aviso provavelmente velho; confirmar no banco. **Não alterei.**

### O06 | baixa | "Claude e Codex" depois que o Codex foi dispensado

- `docs/ESTADO-ATUAL.md:70`, `docs/manual/10-operacao-e-tecnologia.md:131`. Existe também `docs/codex/`.

### O07 | baixa | "Contrato da coordenação" que não está no repo

- `docs/PADRAO-EVA.md:27` ("Faixas por frente estão no contrato da coordenação"). O manual 19 agora explica a faixa de migrations.

### O08 | baixa | Manual 07 lista passos possivelmente já feitos

- `docs/manual/07-mobipedidos.md:51-53` (PR #700 "workflow próprio", PR #706 "mesclado e publicado"). O workflow `deploy-mobipedidos-web.yml` existe; não achei merge de #706.

### O09 | baixa | `eva-handoff` citado, fora do repo

- `docs/ESTADO-ATUAL.md:54` (`eva-handoff/frentes-28-10/LIGAR-APOS-DEPLOY.md`, `ligar-flags-trem47.sql`). Não existe no repo.

### N01 | baixa | Contagens de Edge Functions — **corrigido no manual**

- Manual 10 dizia "cerca de 100" e 01/08 "27 funções `gestor-*`". Hoje: 178 pastas em `supabase/functions` (sem `_shared`) e 30 `gestor-*` no trem GF. Na `main` ainda são 175 e 27: o número 30 só vale depois do merge do trem GF.

## 4. Achados adicionais desta revisão (processo)

### P01 | média | O arquivo de escopo de todo trem diz "candidato", mesmo o já publicado

- Os 13 arquivos `docs/eden/specs/eva-trem-*-release-*.json` (trens 47 a 54, funil-site, cadastro-código, portal-rotas, whatsapp-flutuante, site-cadastro) têm `"state": "CANDIDATE_PENDING_MAIN_CERTIFICATION"`, inclusive os que estão em produção. Nada no repositório diz qual trem foi publicado; só o `ESTADO-ATUAL.md` (que está atrasado, ver O01) e o `/readyz`.

### P02 | média | Registrar um trem exige mexer em cerca de 8 pontos

- Exemplo, `86cc8ac24` (Trem 54): `deploy-production.yml` (opção na lista, `case` de validação, passo do manifesto, passo `--expected-migrations`, variável de domínio), `eva-pr156-backend-substrate-package-20260819.json`, `scripts/eden/check-trem-unico-release-scope.mjs`, script e teste de reconciliação de migrations, teste `eva-trem-unico-release-scope`. O workflow tem mais de 4 000 linhas e uma lista `edge_manifest` com mais de 150 opções; o limite de 25 inputs do `workflow_dispatch` já obrigou a remover um input em `39d75a08a` (#1049). Sugestão: gerar essas entradas a partir do JSON do trem.

### P03 | média | Seis ou sete selos do `regras-estado.json` foram revalidados; o resto não

- O manual 15 mostra "Selos conferidos em 04/11/2026". Só confirmei contra o `ESTADO-ATUAL.md` os selos de captação (conversões, Meta Ads, disparo pausado), meio/dono do lead e teto de contato. Status do cliente, cortesia, degustação, comissão e cadastro seguem como estavam em 25/10; confirmar com o dono antes de confiar na data.

### P04 | baixa | Itens do relatório da frente 8 que já estão velhos

- O relatório diz que `eas.json` não define `EXPO_PUBLIC_API_URL`, que `app.config.ts` não declara permissões Android e que o app não trata `423`. Em 04/11, no repositório do app, `eas.json` define a URL (homolog em development/preview, `app.mobimedical.com.br` em production), `app.config.ts:30` declara `CAMERA` e `RECORD_AUDIO`, e `src/api/client.ts` e `src/features/cadastro/Wizard.tsx` referenciam `423`/`session_locked`. Há alterações não commitadas em `app.config.ts` e `eas.json` (sessão `trem-c-app-fixes`). Reconferir os P0 antes de agir.

### P05 | baixa | Scripts de rollback ainda no repositório

- `scripts/rollback-production-vps.sh` e `scripts/rollback-vps.sh` continuam, embora a política seja forward-fix; nenhum workflow os chama (não verificado a fundo).

## 5. Não confirmado

1. `.gitleaksignore` tem 8 entradas `generic-api-key` (fixtures e `docs/eden/prebuild`). `AGENTS.md:51` diz "nunca esconder com `.gitleaksignore`". Não verifiquei se alguma esconde credencial real.
2. `ci.yml` só dispara em mudanças de `src/**`, `supabase/**`, `scripts/**`, `.github/workflows/**` etc.; um PR só de docs não roda `quality-and-staging`. `AGENTS.md:33` diz "antes do merge, use o CI workflow do PR". Não sei se a proteção de branch exige o check.
3. `docs/manual/05-whatsapp-e-chips.md:53` (chip01: 30/dia nos 3 primeiros dias, depois 50) × `:82` (rampa 20, 50, 80, 120). Podem ser limites de naturezas diferentes.
4. `docs/manual/02-mobimedical.md`: Empresa de 1 a 4 vidas a R$ 39,90 por vida está correto com a flag `eva.proposta_empresa_preco_faixa` OFF; muda quando ligar (2 vidas R$ 59,90, 3 R$ 89,90, 4 R$ 108,90 em `mobimedical-patient-catalog-plans.ts:35-50`).
5. `docs/ESTADO-ATUAL.md:144` diz "(Hostinger)" para o DNS; o manual 10 diz VPS Contabo.
6. Homologação: manual 10 diz "em montagem", ESTADO diz "recriando homolog".
7. `docs/manual/09-academy.md`: números "9 módulos, 37 aulas, 40 questões, 9 simulações" e o redirect para `0.0.0.0:3000` dependem de produção.

Observação extra: `src/pages/EdenPage.tsx` e `src/components/eva/EdenWorkspaceShell.tsx` não têm importador (a rota `/eden/*` só redireciona, `src/App.tsx:249-252`). É código morto, o que o `PADRAO-EVA.md:47` manda remover.

## O que foi conferido e está correto

`bun run padrao`, `format:check`, `typecheck`, `lint`, `test:e2e` (isola a rede, exige Linux com `unshare`/`iptables`), job `quality_core_static`, `scripts/padrao-eva-baseline.json`, `deploy-production.yml` (só `workflow_dispatch`), `deploy-homolog.yml` (`recriar_banco`), `rollback-production.yml` (bloqueia o rollback), `src/lib/eva/c-level-spaces.ts`, `product-portfolio.ts`, os componentes de `src/components/eva/primitives.tsx`, 38 flags citadas existem em migrations, as RPCs citadas, os preços do MobiMedical, a precedência do status do cliente e os caminhos de `/opt/evadisparador/production/{runtime,scheduler}.env`. Nenhum workflow novo desde 26/10, então a regra "não crie workflow" não é contradita.
