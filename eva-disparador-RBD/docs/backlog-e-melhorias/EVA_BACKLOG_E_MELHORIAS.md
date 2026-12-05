# EVA - Fonte Viva de Backlog, Melhorias e Analise Forense

> Documento operacional vivo para nao perder contexto, decisoes, pendencias,
> riscos e regras de negocio da EVA.
>
> Status do documento: fonte de dados, backlog e roteiro de execucao.
> Este arquivo nao autoriza exclusao, migration, deploy, restart, alteracao
> manual em producao, ativacao de provedor ou efeito externo.

## 0. Como Usar Este Documento

Este MD deve ser atualizado sempre que algo for analisado, implementado,
testado, bloqueado ou adiado.

Regra de atualizacao:

- Quando uma tarefa for feita, marcar status, data, evidencia e arquivos.
- Quando uma tarefa for adiada, registrar motivo e proximo criterio de retomada.
- Quando aparecer codigo legado, classificar como `KEEP`, `MERGE`,
  `CONCEPT-MERGE`, `ARCHIVE`, `DELETE-CANDIDATE` ou `INVESTIGATE`.
- Quando houver risco de producao, registrar a cadeia de prova ou marcar como
  `NAO COMPROVADO`.
- Quando uma decisao mudar, preservar a decisao antiga como historico.

Campos padrao para novas entradas:

```text
ID:
Bloco:
Prioridade:
Status:
Por que existe:
Regra de negocio:
Onde olhar:
Evidencia atual:
Risco:
Proxima acao:
Teste/aceite:
Atualizado em:
```

## 1. Decisao Mestre da EVA

A EVA deve ser a plataforma empresarial central da Yatta.

Modelo desejado:

```text
Site Yatta
 -> CPF/e-mail + senha
 -> Supabase Auth
 -> perfil ativo
 -> empresa/franquia/produto/capability
 -> visao correta dentro da EVA
```

Visoes de negocio:

- **C-Level EVA:** visao completa de backoffice, configuracoes, produtos,
  franquias, campanhas, chips, agentes, financeiro, Academy e Clinica.
- **Franquia:** gestao da unidade/franquia e produtos liberados pelo C-Level.
- **Supervisor:** coordenacao da equipe de vendas com menos opcoes que a
  franquia.
- **Vendedor:** execucao comercial, CRM, leads, funil, inbox e campanhas
  permitidas.
- **Paciente:** experiencia separada no Portal do Paciente, mas autenticacao
  deve ser Supabase Auth.

Decisoes ja alinhadas:

- Supabase Auth e a autoridade alvo de autenticacao.
- MobiMedical deve ir para dentro da EVA como modulo/produto/configuracao.
- Configuracoes e ajustes da MobiMedical pertencem ao login/admin da EVA.
- Portal do Paciente pode continuar como UX separada, mas nao como auth
  paralela fora do Supabase.
- Gestor Central e Portal antigo nao devem mais decidir login da EVA.
- Academy deve ser reconciliada com Supabase Auth/EVA.
- `promocao_ifood` esta fora desta rodada, salvo dependencia real comprovada.

## 2. Guardrails de Seguranca

Proibido sem autorizacao explicita:

- apagar repositorios, pastas, scripts, migrations, tabelas, Edge Functions,
  containers, imagens, workflows, dominios ou secrets;
- executar migration, seed, purge, rollback, deploy, restart ou reload de proxy;
- ativar WhatsApp, email, ERP, Asaas, Salvy, MobiMedical real,
  `eva.queue_kernel`, campanhas, pagamentos ou chamadas reais a provedores;
- transformar `DELETE-CANDIDATE` em exclusao fisica;
- considerar documentacao, teste local ou workflow como prova de producao;
- expor `service_role` para browser ou usar metadata editavel pelo usuario como
  autorizacao;
- usar papel global como substituto de empresa, membership e capability.

Producao e sempre **forward-fix**:

- nunca voltar para SHA, imagem, migration ou release antigo;
- corrigir incidente com novo commit validado;
- manter artefatos antigos apenas para auditoria e comparacao.

## 3. Estado Atual do Worktree

Arquivos ja alterados antes deste documento, nao mexer sem revisar autoria:

- `scripts/portal-source/16ac8b082d21371547baa921b7e74fbd785f3ad6/app/page.tsx`
- `scripts/portal-source/direct-eva-v1/app/page.tsx`
- `supabase/migrations/20260722061555_cofre_campaign_control.sql`

Arquivo criado para controle:

- `docs/backlog-e-melhorias/EVA_BACKLOG_E_MELHORIAS.md`

## 4. Padrao de Evidencia

Producao so esta comprovada quando houver:

```text
dominio -> proxy -> porta -> processo/container -> imagem/working dir
-> Git SHA -> branch/repo -> envs/gates -> logs
```

Feature so esta comprovada quando houver:

```text
regra -> entrada -> implementacao -> API/worker -> persistencia
-> saida -> consumidor -> teste/evidencia
```

Integracao so esta comprovada quando houver:

```text
chamador -> config -> credencial/referencia -> endpoint -> tratamento
-> persistencia -> retry/error
```

Classificacao de conhecimento legado:

| Classe                       | Significado                                         | Acao permitida agora         |
| ---------------------------- | --------------------------------------------------- | ---------------------------- |
| `KEEP`                       | Ativo, necessario ou com valor comprovado           | Preservar e testar           |
| `MERGE`                      | Implementacao melhor que deve entrar na EVA atual   | Planejar portabilidade       |
| `CONCEPT-MERGE`              | Regra/UX/conceito util, mas arquitetura legada ruim | Reimplementar na EVA         |
| `ARCHIVE`                    | Historico sem execucao ativa                        | Congelar com hash e contexto |
| `DELETE-CANDIDATE`           | Potencialmente obsoleto/duplicado                   | Nao apagar ainda             |
| `INVESTIGATE`                | Evidencia insuficiente ou conflito                  | Investigar                   |
| `CURRENT_BETTER_THAN_LEGACY` | EVA atual ja e superior                             | Proteger contra regressao    |

## 5. Analise Forense Atual

### 5.1 Login atual ainda e Portal-first

**Status:** Corrigido localmente no Bloco 1 em 2026-08-12. Evidencia abaixo e
historica e explica por que o Bloco 1 existia.

**Por que importa:** o usuario abriu o sistema e viu uma tela antiga/errada que
nao deveria mais aparecer. Isso causa retrabalho, confusao operacional e risco
de autenticar no fluxo errado.

**Evidencia local:**

- `src/pages/Login.tsx` define `YATTA_PORTAL_URL = "https://www.yattatecnologia.com/"`.
- `src/pages/Login.tsx` monta `open=disparador_freemobi`.
- `src/pages/Login.tsx` faz `window.location.replace(portalUrl)` quando nao ha
  usuario autenticado.
- A pagina nao renderiza formulario CPF/senha.
- `src/hooks/useAuth.ts` ja possui `signIn(identifier, password)`.
- `src/hooks/useAuth.ts` chama `/functions/v1/eva-auth-login`.
- `supabase/functions/eva-auth-login/index.ts` autentica por CPF/e-mail e senha
  e devolve sessao Supabase.

**Conclusao:** o autenticador novo existe, mas a porta visivel ainda manda o
usuario para o Portal antigo. **Estado atual do worktree:** `Login.tsx` foi
alterado para formulario CPF/e-mail + senha, usando `useAuth().signIn`.

### 5.2 Bootstrap por SSO/Portal ainda existe

**Status:** Corrigido localmente no frontend; pendente no backend/compat.
Evidencia abaixo e historica para frontend e ainda atual para backend.

**Evidencia local:**

- `src/hooks/useAuth.ts` le `sso_token`.
- `src/hooks/useAuth.ts` chama `/auth/portal-session`.
- `src/server.ts` expoe `/auth/portal-session`.
- `src/server.ts` usa `YATTA_PORTAL_INTERNAL_URL`, `CENTRAL_API_KEY`,
  `/api/sso/validate` e `SUPABASE_SERVICE_ROLE_KEY`.
- `src/server.ts` gera magic link Supabase via `/auth/v1/admin/generate_link`.

**Estado atual do worktree:** `useAuth.ts` nao le mais `sso_token`, nao chama
`/auth/portal-session` e nao usa `verifyOtp` no bootstrap. O backend
`/auth/portal-session` permanece como compatibilidade ate prova de callers.

**Risco:** mesmo com formulario direto, um fluxo antigo fora do frontend
principal pode continuar trocando token do Portal por sessao Supabase.

**Decisao:** no Bloco 1, remover do caminho padrao. O corte definitivo fica
apos prova de runtime/logs.

### 5.3 Shared security ainda fala Portal Yatta

**Status:** P1 aberto.

**Evidencia local:**

- `supabase/functions/_shared/request-security.ts` aceita
  `x-eva-portal-session`.
- O helper propaga esse header.
- As mensagens ainda instruem o usuario a entrar pelo Portal Yatta.
- Chamadas a `eva_assert_portal_session_if_enforced` e
  `eva_assert_active_profile` aparecem no helper.
- As definicoes dessas RPCs nao foram encontradas nas migrations locais durante
  a varredura.

**Risco:** algumas Edge Functions podem rejeitar usuario Supabase-only se ainda
exigirem sessao Portal.

**Proxima acao:** conferir Supabase remoto e logs antes de remover. Trocar por
JWT Supabase + perfil ativo + membership/capability.

### 5.4 Admin de usuarios tem risco tenant/global

**Status:** P1 do Bloco 2.

**Evidencia local:**

- `supabase/functions/admin-create-user/index.ts` usa `service_role`.
- A autorizacao observada depende de papel global `admin`.
- A funcao cria/edita dados em `auth.users`, `profiles`, `user_roles` e
  `eva_identity_profiles`.
- Chamadores locais incluem `src/pages/AdminUsersPage.tsx`,
  `src/pages/CrmPage.tsx` e `src/components/crm/CrmConfigDialog.tsx`.

**Risco:** um admin global pode ter poder demais sem `empresa_id`, membership
ativa e capability `users:manage`.

**Regra futura:** toda funcao que recebe `empresa_id` e usa `service_role` deve
autorizar escopo antes de leitura/gravação privilegiada.

### 5.5 Academy ainda nao esta comprovada como 100% Supabase

**Status:** P1 do Bloco 2.

**Evidencia local:**

- `scripts/central-auth-source/server.js` contem logica Academy, grants e SSO.
- Ha geracao de token SSO para Academy via `central_sso_tokens`.
- `eva-auth-login` aceita origem `https://academy.yattatecnologia.com`.
- Nao foi comprovado nesta rodada que Academy ja usa Supabase Auth/EVA como
  autoridade unica.

**Regra de negocio:** Academy deve ser modulo/experiencia liberada pela EVA, sem
senha, sessao, tenant ou RBAC paralelo.

### 5.6 Clinica, MobiMedical e paciente

**Status:** P1/P2 do Bloco 2.

**Evidencia local:**

- `supabase/functions/simulator-mobmedical`, `simulator-clinic-create`,
  `mobmedical-probe` e `process-message` aparecem como superficies relevantes.
- `docs/financeiro-eva-v11-manual-executavel.md` registra regras de MobiMedical
  e historico financeiro/operacional.
- `docs/codex/eva-v11-production-snapshot.md` registra contexto de tenant
  MobiMedical e equipe Home Office.
- Componentes de configuracao exibem MobiMedical no wizard.

**Regra de negocio:** MobiMedical deve ser produto/modulo dentro da EVA. O
Portal do Paciente pode ser separado na experiencia, mas identidade deve ser
Supabase Auth. CPF nunca deve ser senha ou credencial previsivel.

### 5.7 Workflows e scripts podem reintroduzir legado

**Status:** P2 do Bloco 3.

**Evidencia local:**

- `.github/workflows/deploy-central-auth-forward.yml`
- `.github/workflows/deploy-central-portal-direct-eva.yml`
- `.github/workflows/reconcile-central-smoke-login-once.yml`
- `scripts/central-auth-source/server.js`
- `scripts/portal-source/*/app/page.tsx`

**Risco:** mesmo corrigindo a EVA, um deploy/manual workflow antigo pode trazer
de volta tela de catalogo/sistemas.

**Decisao:** nao apagar agora. Classificar, arquivar e bloquear somente apos
prova de runtime e trafego.

## 6. Regras de Negocio a Preservar

### 6.1 Autenticacao e autorizacao

- Todos os usuarios devem estar no mesmo lugar: Supabase Auth.
- C-Level entra direto na EVA completa.
- Franquia tem gestao da franquia e produtos habilitados pelo C-Level.
- Supervisor coordena equipe com menos opcoes que franquia/C-Level.
- Vendedor trabalha no escopo comercial permitido.
- Paciente usa portal separado, mas autenticado pelo Supabase.
- Login decide identidade; EVA decide permissao por perfil, empresa, role,
  membership, capability e produto.

### 6.2 Produtos, franquias e campanhas

- Produtos sao habilitados pela EVA para franquias/clientes.
- Campanhas sao configuradas pela EVA e liberadas por franquia/cliente.
- Chips, agentes e provedores pertencem a EVA.
- Se um cliente/franquia vender produto diferente, o onboarding do produto
  ocorre na EVA e a campanha roda somente no escopo autorizado.

### 6.3 MobiMedical

- MobiMedical entra dentro da EVA.
- Admin/configuracao MobiMedical nao deve ter login separado.
- Historico financeiro/operacional deve ser preservado ou limpo somente com
  escopo aprovado, auditoria e rollback forward-fix.
- Integracao MobiMedical e provider externo, nao autoridade de usuario.

### 6.4 Financeiro, ERP e efeitos externos

- Financeiro interno EVA V11 deve permanecer separado de gateway/banco externo.
- ERP, Asaas, Salvy, WhatsApp, email e filas executaveis permanecem fail-closed
  ate autorizacao explicita.
- Nenhum pagamento, campanha, disparo, criacao clinica ou chamada real a
  provedor deve ser ativado por acidente durante auth/limpeza.

## 7. Bloco 1 - Correcao Acelerada do Login

### 7.1 Objetivo

Corrigir a porta de entrada sem refazer a EVA:

```text
Login EVA direto
 -> CPF/e-mail + senha
 -> eva-auth-login
 -> Supabase Auth
 -> rota autorizada
```

### 7.2 Por que fazer agora

- O usuario viu tela antiga/errada.
- O login Supabase ja existe e esta sem consumidor na tela principal.
- A correcao reduz retrabalho imediatamente.
- Evita continuar usando Portal/Gestor Central como entrada padrao.

### 7.3 Onde mexer primeiro

| Arquivo                                          | Motivo                                  | Acao                                     |
| ------------------------------------------------ | --------------------------------------- | ---------------------------------------- |
| `src/pages/Login.tsx`                            | Hoje redireciona para Portal            | Criar formulario CPF/e-mail + senha      |
| `src/hooks/useAuth.ts`                           | Ja tem `signIn`; tambem tem `sso_token` | Usar `signIn`; remover prioridade do SSO |
| `tests/unit/login-routing-contract.test.ts`      | Contrato ainda aceita legado            | Inverter para proibir Portal             |
| `tests/unit/supabase-only-auth-contract.test.ts` | Garante Supabase Auth                   | Expandir contrato anti-regressao         |
| `tests/unit/server-readiness.test.ts`            | Ainda testa Portal session              | Ajustar conforme corte escolhido         |

### 7.4 Evitar no primeiro corte

| Area                   | Por que evitar agora                              |
| ---------------------- | ------------------------------------------------- |
| `request-security.ts`  | Pode afetar muitas Edge Functions                 |
| `admin-create-user`    | Problema P1 de tenant, nao bloqueia tela de login |
| migrations             | Risco alto e nao necessario para trocar tela      |
| scripts Portal/Central | Historico/forense; nao apagar sem prova           |
| workflows Central      | Desativar depois de provar runtime e substituto   |

### 7.5 Tarefas do Bloco 1

| ID    | Tarefa                                                    | Prioridade | Status               | Aceite                                           |
| ----- | --------------------------------------------------------- | ---------: | -------------------- | ------------------------------------------------ |
| B1-01 | Trocar `Login.tsx` para formulario CPF/e-mail + senha     |         P0 | Feito local          | Nao redireciona para Yatta/Portal                |
| B1-02 | Usar `useAuth().signIn` existente                         |         P0 | Feito local          | Chama `eva-auth-login`                           |
| B1-03 | Preservar `next` seguro                                   |         P0 | Feito local          | URL externa rejeitada                            |
| B1-04 | Remover `open=disparador_freemobi` do login padrao        |         P0 | Feito local          | Teste falha se voltar                            |
| B1-05 | Despriorizar `sso_token` no bootstrap                     |         P0 | Feito local          | Login padrao nao chama `/auth/portal-session`    |
| B1-06 | Atualizar testes anti-Portal                              |         P0 | Feito local          | Testes falham se Portal voltar                   |
| B1-07 | Validar C-Level, supervisor/vendedor e usuario sem acesso |         P0 | Pendente credenciais | Smoke real com perfis ainda necessario           |
| B1-08 | Provar runtime antes de deploy                            |         P0 | Feito                | Inventario pos-release `31653683777`             |
| B1-09 | Deploy forward-fix                                        |         P0 | Feito parcial        | App/portal publicados; smoke com perfis pendente |
| B1-10 | Atualizar este MD com resultado                           |         P0 | Feito pos-release    | Status/evidencia preenchidos                     |

### 7.6 Testes minimos

- Login renderiza CPF/e-mail e senha.
- CPF formatado e numerico funcionam.
- CPF invalido nao chama autenticacao.
- Senha invalida mostra erro generico.
- `PASSWORD_RESET_REQUIRED` orienta reset.
- Sucesso chama `supabase.auth.setSession`.
- `next` externo e bloqueado.
- `Login.tsx` nao contem `www.yattatecnologia.com`.
- `Login.tsx` nao contem `open=disparador_freemobi`.
- Login padrao nao manda para `/gestor-usuarios`.
- C-Level entra no backoffice EVA.
- Vendedor/supervisor nao recebem visao C-Level.
- Usuario inativo recebe bloqueio dentro da EVA.

### 7.7 Comandos

```powershell
pnpm vitest run tests/unit/login-routing-contract.test.ts tests/unit/supabase-only-auth-contract.test.ts tests/unit/server-readiness.test.ts src/lib/eva/v11/workspace-routing.test.ts
pnpm vitest run tests/unit/login-safe-next.test.ts tests/unit/ProtectedRoute.test.tsx
pnpm typecheck
$env:VITE_SUPABASE_URL='https://example.supabase.co'; $env:VITE_SUPABASE_PUBLISHABLE_KEY='sb_publishable_ci_placeholder'; pnpm build
pnpm exec playwright test tests/e2e/eva-brand.spec.ts tests/e2e/eva-v11-gates.spec.ts --project=desktop-chromium
pnpm exec playwright test tests/e2e/eva-brand.spec.ts tests/e2e/eva-v11-gates.spec.ts --project=mobile-chromium
pnpm exec playwright test --project=desktop-chromium --project=mobile-chromium
```

Se tocar workers:

```powershell
pnpm typecheck:workers
```

### 7.8 Done do Bloco 1

- [x] Login padrao e Supabase Auth centralizado via Edge Function EVA.
- [x] Tela antiga nao aparece no caminho padrao do frontend local.
- [x] Testes unitarios protegem contra retorno do Portal no login.
- [x] Typecheck passa.
- [x] Build passa.
- [x] E2E desktop do Bloco 1 passa em ambiente com navegador Playwright instalado.
- [x] E2E mobile do Bloco 1 passa em ambiente com navegador Playwright instalado.
- [x] Suite E2E completa passa localmente com build contendo env fake de CI.
- [x] `safeNextPath` possui teste funcional contra open redirect e paths legados.
- [x] `ProtectedRoute` possui teste de usuario anonimo preservando `next`.
- [x] Login possui E2E de credenciais invalidas e `PASSWORD_RESET_REQUIRED`.
- [x] Producao roda SHA novo forward-fix.
- [ ] Smoke real confirma C-Level e perfis principais.
- [x] Pendencias Bloco 2/3 continuam registradas aqui.

## 8. Bloco 2 - Unificacao Real

### 8.1 Objetivo

Unificar identidade, usuarios, produtos, Academy, Clinica, MobiMedical,
Paciente e permissoes na arquitetura EVA/Supabase.

### 8.2 Backlog detalhado

| ID    | Tema                                        | Por que fazer                                 | Onde olhar                                                      | Status                                                |
| ----- | ------------------------------------------- | --------------------------------------------- | --------------------------------------------------------------- | ----------------------------------------------------- |
| B2-01 | Inventario Supabase remoto                  | Real DB vence GitHub antigo                   | Supabase Auth, tabelas, RPCs, Edge Functions                    | Parcial: metadata/functions/advisors coletados        |
| B2-02 | Reconciliar usuarios                        | Todos devem estar no mesmo Auth               | `auth.users`, `profiles`, `user_roles`, `eva_identity_profiles` | SQL read-only executado; ha divergencias de cobertura |
| B2-03 | Resolver CPF/email divergente               | Login por CPF depende de identidade unica     | `eva_identity_profiles`                                         | SQL read-only sem duplicidade CPF/email               |
| B2-04 | Usuarios `pending_reset`                    | Pode bloquear operacao                        | `eva-auth-login`, Supabase Auth                                 | Parcial: fluxo remoto confirmado                      |
| B2-05 | Reescrever `admin-create-user`              | Evitar admin global sem tenant                | `admin-create-user`, AdminUsersPage, CrmPage                    | P0 para proximo PR                                    |
| B2-06 | Matriz de roles/capabilities                | Garantir C-Level/franquia/supervisor/vendedor | roles, memberships, capabilities                                | Aberto                                                |
| B2-07 | Academy Supabase-only                       | Eliminar SSO Central                          | `scripts/central-auth-source`, Academy runtime                  | P0: remoto ainda depende de Central/Gestor            |
| B2-08 | Clinica/MobiMedical auth                    | Separar provider de identidade                | simulator, process-message, mobmedical shared                   | Aberto                                                |
| B2-09 | Portal Paciente Supabase                    | UX separada, auth unificada                   | portal paciente, patient identity mapping                       | Aberto                                                |
| B2-10 | Remover exigencia Portal nas Edge Functions | Supabase Auth deve bastar                     | `_shared/request-security.ts`                                   | P0: remoto ainda chama portal assertion               |
| B2-11 | Validar RLS                                 | Evitar vazamento multiempresa                 | migrations, Supabase remoto                                     | P0: advisors com achados criticos                     |
| B2-12 | Inventario de effects OFF                   | Evitar disparo/pagamento/provedor             | queues, workers, flags                                          | Aberto                                                |

### 8.3 Entregaveis do Bloco 2

- `identity-inventory.json`
- `identity-reconciliation.csv`
- `rbac-capability-matrix.csv`
- `academy-feature-matrix.csv`
- `clinic-patient-flow-matrix.csv`
- `external-effect-register.csv`
- `B2_DECISIONS.md`
- `B2_TEST_PLAN.md`

### 8.4 Gates do Bloco 2

Nao implementar migracao real antes de:

- inventario remoto de Supabase;
- usuarios reconciliados;
- testes negativos de isolamento entre empresas;
- prova de efeitos externos OFF;
- plano de migracao idempotente;
- criterio de rollback forward-fix;
- aprovacao explicita.

## 9. Bloco 3 - Higienizacao e Preservacao

### 9.1 Objetivo

Limpar a bagunca sem jogar fora conhecimento util.

### 9.2 Backlog detalhado

| ID    | Tema                                   | Por que fazer                                     | Onde olhar                                     | Status |
| ----- | -------------------------------------- | ------------------------------------------------- | ---------------------------------------------- | ------ |
| B3-01 | Inventario legado barato               | Saber o que existe sem gastar dias                | repos, branches, recovery, scripts             | Aberto |
| B3-02 | Hash/cache por SHA                     | Nao reauditar a mesma versao                      | Git, manifests                                 | Aberto |
| B3-03 | Excluir lixo de leitura profunda       | Acelerar sem perder conhecimento                  | `node_modules`, build, cache, binarios         | Aberto |
| B3-04 | Classificar Portal/Central             | Evitar redeploy antigo                            | `scripts/portal-source`, `central-auth-source` | Aberto |
| B3-05 | Classificar workflows Central          | Podem reintroduzir legado                         | `.github/workflows/*central*`                  | Aberto |
| B3-06 | Feature Supremacy Score                | Escolher melhor implementacao                     | branches/repos/snapshots                       | Aberto |
| B3-07 | Registrar `CURRENT_BETTER_THAN_LEGACY` | Evitar regressao                                  | comparacao feature a feature                   | Aberto |
| B3-08 | `CONCEPT-MERGE`                        | Preservar ideias boas sem copiar arquitetura ruim | telas, regras, prompts, UX                     | Aberto |
| B3-09 | Allowlist de limpeza futura            | Remover so com seguranca                          | logs, trafego, backup, substituto              | Aberto |
| B3-10 | Diagramas Mermaid                      | Facilitar entendimento                            | auth, runtime, dependencias                    | Aberto |

### 9.3 Feature Supremacy Score

Pontuar cada implementacao candidata de 0 a 5:

- completude funcional;
- seguranca;
- testes;
- observabilidade;
- escalabilidade;
- compatibilidade com Supabase/EVA;
- UX/operacao;
- risco de regressao.

Regra: codigo legado so entra na EVA se vencer por evidencia. Ideias boas podem
virar `CONCEPT-MERGE`.

### 9.4 Entregaveis do Bloco 3

- `legacy-inventory.json`
- `feature-supremacy-score.csv`
- `legacy-decision-register.csv`
- `CURRENT_BETTER_THAN_LEGACY.csv`
- `CONCEPT_MERGE_CANDIDATES.md`
- `runtime-dependency-graph.mmd`
- `cleanup-candidates.md`
- `B3_CONSOLIDATION_PLAN.md`

## 10. O Que Ainda Falta Olhar

### 10.1 Runtime/producao

- [ ] DNS/dominios reais.
- [ ] Proxy e rotas.
- [ ] Containers/processos.
- [ ] Imagens/working dirs.
- [ ] SHA em producao.
- [ ] Variaveis Supabase.
- [ ] Logs de login.
- [ ] Logs de `/auth/portal-session`.
- [ ] Logs de chamadas ao Portal/Gestor Central.

### 10.2 Supabase remoto

- [ ] Edge Functions ativas.
- [ ] Migrations aplicadas.
- [ ] RPCs `eva_assert_portal_session_if_enforced` e `eva_assert_active_profile`.
- [ ] RLS de tabelas de usuario/empresa.
- [ ] Duplicidade CPF/email.
- [ ] Usuarios sem perfil/role/empresa.
- [ ] `central_*`, `eva_auth_identities`, `eva_legacy_identities`.
- [ ] Uso de `service_role` por funcao.

### 10.3 Produto/negocio

- [ ] Mapa final C-Level/franquia/supervisor/vendedor/paciente.
- [ ] Produtos liberaveis por franquia.
- [ ] Campanhas por franquia/produto.
- [ ] Agentes e chips por escopo.
- [ ] MobiMedical como produto EVA.
- [ ] Academy como modulo EVA.
- [ ] Portal Paciente com Supabase Auth.

### 10.4 Legado

- [ ] `scripts/central-auth-source`.
- [ ] `scripts/portal-source`.
- [ ] workflows Central/Portal.
- [ ] branches de recovery.
- [ ] docs conflitantes de producao.
- [ ] referencias a Gestor Central.
- [ ] referencias a Portal Yatta.

## 11. Diagramas

### 11.1 Fluxo alvo de login

```mermaid
flowchart TD
  A["Site Yatta"] --> B["Login CPF/e-mail + senha"]
  B --> C["Edge Function eva-auth-login"]
  C --> D["Supabase Auth"]
  D --> E["Sessao Supabase no cliente"]
  E --> F["Perfil ativo"]
  F --> G["Empresa / membership / capability"]
  G --> H{"Visao autorizada"}
  H --> I["C-Level EVA"]
  H --> J["Franquia"]
  H --> K["Supervisor"]
  H --> L["Vendedor"]
  H --> M["Paciente via portal separado"]
```

### 11.2 Legado a retirar do caminho padrao

```mermaid
flowchart TD
  A["Login antigo"] --> B["Portal Yatta"]
  B --> C["open=disparador_freemobi"]
  C --> D["sso_token"]
  D --> E["/auth/portal-session"]
  E --> F["/api/sso/validate Gestor Central"]
  F --> G["Supabase magic link"]
  G --> H["Sessao EVA"]
  B -. "remover do caminho padrao" .-> I["Tela de sistemas antigos"]
```

## 12. Registro de Atualizacoes

| Data       | Mudanca                                                                                                                                                              | Autor           | Evidencia                                                                                                                                    |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-08-12 | Criado MD vivo com Bloco 1, Bloco 2, Bloco 3 e analise forense inicial                                                                                               | Codex           | Este arquivo                                                                                                                                 |
| 2026-08-12 | Bloco 1 implementado localmente: login direto EVA/Supabase, remocao do bootstrap `sso_token` do frontend, testes anti-Portal e E2E atualizados                       | Codex           | `src/pages/Login.tsx`, `src/hooks/useAuth.ts`, `tests/unit/*auth*`, `tests/e2e/eva-*`                                                        |
| 2026-08-12 | Validacoes locais iniciais do Bloco 1                                                                                                                                | Codex           | `pnpm vitest ...` passou 15 testes; `pnpm typecheck` passou; `pnpm build` passou; E2E inicialmente bloqueado por Chromium Playwright ausente |
| 2026-08-12 | Chromium Playwright instalado e E2E desktop do Bloco 1 corrigido                                                                                                     | Codex           | `pnpm exec playwright install chromium`; E2E desktop passou 7 testes                                                                         |
| 2026-08-12 | `PASSWORD_RESET_REQUIRED` passou a ser preservado do payload da Edge Function ate a UI                                                                               | Codex           | `src/hooks/useAuth.ts`, `src/pages/Login.tsx`                                                                                                |
| 2026-08-12 | Playwright passou a subir o app por lancador Node compatível com CI Bun e ambiente local PNPM                                                                        | Codex           | `playwright.config.ts`, `scripts/playwright-webserver.mjs`                                                                                   |
| 2026-08-12 | E2E mobile do Bloco 1 validado                                                                                                                                       | Codex           | `pnpm exec playwright test tests/e2e/eva-brand.spec.ts tests/e2e/eva-v11-gates.spec.ts --project=mobile-chromium` passou 7 testes            |
| 2026-08-12 | Rodada multiagente Terra/Luna consolidou NO-GO para deploy ate existir SHA candidato, CI verde, prova runtime VPS, validacao Supabase e smoke real                   | Codex + agentes | Terra coordenacao/release, Luna Supabase/Auth, Luna QA                                                                                       |
| 2026-08-12 | Cobertura local reforcada com teste funcional de `safeNextPath`, redirecionamento anonimo preservando `next`, E2E de credencial invalida e `PASSWORD_RESET_REQUIRED` | Codex           | `pnpm vitest ...` passou 30 testes focados; E2E completo desktop/mobile passou 24 testes                                                     |
| 2026-08-12 | PR do Bloco 1 criado e rebaseado sobre `main`, sem conflitos e com CI verde                                                                                          | Codex           | PR #88; SHA candidato `8fb8835f3dfb1037ea9404926ad4ee4a81be6b0e`; `quality-and-staging` passou                                               |
| 2026-08-12 | Inventario VPS read-only executado com sucesso para prova de runtime                                                                                                 | Codex           | Run `31649388494`; producao ativa `eva-production-df8602ea3212`; imagem `eva-web:df8602ea3212cfcdb212005f0757ce3e6125995b`                   |
| 2026-08-12 | Evidencia VPS confirmou que Portal/Gestor Central ainda existem no caminho publico atual e precisam sair do fluxo padrao                                             | Codex           | Caddy redireciona `/login` e `/entrar` para `/gestor-usuarios/`; Portal exibe "Sistemas disponiveis"; `web_vs_central_key_match=false`       |
| 2026-08-12 | PR #88 mergeado em `main` para Bloco 1A                                                                                                                              | Codex           | Merge commit `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`; CI `quality-and-staging` verde em `main`                                            |
| 2026-08-12 | Deploy imutavel de producao executado sem migrations e sem Edge Functions                                                                                            | Codex           | Run `31652889090`; `release_sha=8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`; `apply_migrations=false`; `deploy_edge_functions=false`           |
| 2026-08-12 | Portal publico atualizado para direct-EVA forward-fix                                                                                                                | Codex           | Run `31653568987`; head `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`; portal image `yatta-cofre-app:direct-eva-443110c9b5a7`                   |
| 2026-08-12 | Inventario VPS read-only pos-release confirmou runtime novo                                                                                                          | Codex           | Run `31653683777`; web `eva-production-8bc68ec4ebcc`; scheduler `eva-scheduler-8bc68ec4ebcc`; imagem `eva-web:8bc68ec4...`; healthy          |

## 13. Proximo Passo Operacional

Fechar o Bloco 1 fora do ambiente local, sem iniciar Bloco 2/3. Status atual:
**merge concluido; deploy app/portal concluido; pos-release pendente apenas de
smoke real com credenciais/perfis C-Level, operacional e sem permissao.**

1. [x] Criar commit limpo do Bloco 1, excluindo arquivos sujos preexistentes de Portal e migration.
2. [x] Obter SHA candidato de 40 caracteres e CI verde: candidato historico `8fb8835f3dfb1037ea9404926ad4ee4a81be6b0e`; candidato supersedido `14bc74d5ad816aa0aeae29a7cc561c566191415a`; SHA canonico de `main` para release `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`.
3. [x] Provar runtime real read-only: dominio -> proxy -> porta -> processo/container -> working dir/imagem -> SHA -> branch/repo.
4. [x] Validar Supabase remoto apenas com leituras e agregados sem PII; smoke real com perfis ainda pendente.
5. [x] Confirmar gates fail-closed de release: workflows pularam migrations/Edge Functions; smoke publico nao usou credenciais nem acionou provedores.
6. [x] Fazer deploy forward-fix depois de autorizacao explicita, com `apply_migrations=false` e `deploy_edge_functions=false`.
7. [ ] Confirmar em producao que C-Level entra direto na EVA e perfis operacionais recebem apenas suas visoes.
8. [x] Atualizar este MD com SHA, evidencias, decisoes e pendencias.

### 13.1 Evidencia runtime coletada

- PR: #88, branch `fix/eva-login-supabase-direct`, SHA candidato historico `8fb8835f3dfb1037ea9404926ad4ee4a81be6b0e`, SHA candidato supersedido `14bc74d5ad816aa0aeae29a7cc561c566191415a`, merge commit canonico `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`.
- CI: `quality-and-staging` passou em 2026-08-12 no SHA canonico de `main` `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`; `deploy-staging` ficou `skipped`, sem deploy.
- Inventario VPS read-only: run `31649388494`, concluido com sucesso em 2026-08-12.
- Web ativo em producao: container `eva-production-df8602ea3212`, imagem `eva-web:df8602ea3212cfcdb212005f0757ce3e6125995b`, label `com.yatta.eva.role=web`, healthy.
- Scheduler ativo: `eva-scheduler-df8602ea3212-reactive-next`, release `df8602ea3212cfcdb212005f0757ce3e6125995b`, healthy.
- Proxy publico atual: Caddy ainda redireciona `/login` e `/entrar` para `/gestor-usuarios/` e roteia caminhos EVA para `app:3000`.
- Portal/Gestor Central ainda vivos: dominio principal retorna titulo `EVA - Plataforma Yatta`, Portal contem "Sistemas disponiveis" e lista produtos antigos/legados.
- Contrato antigo desalinhado: `runtime_vs_web_key_match=true`, mas `web_vs_central_key_match=false`; isso reforca a decisao de tirar Central/Portal do caminho padrao.

### 13.2 Pendencias pos-release do Bloco 1A

- Smoke real com credenciais/perfis: login C-Level, login sem permissao, `PASSWORD_RESET_REQUIRED`, rota protegida com `next`, Edge Auth sem `x-eva-portal-session`, e ausencia de chamadas Portal/Central no frontend autenticado.
- Supabase remoto read-only: agregados de usuarios/perfis/roles/memberships/CPF/e-mail/`pending_reset` executados em 2026-08-12. Nao ha duplicidade CPF/email nem `pending_reset`, mas ha divergencias de cobertura e legado Central preenchido.
- Ajuste de proxy/entrada publica executado: `www.yattatecnologia.com/login` e `/entrar` redirecionam para `https://crm.yattatecnologia.com/login`; `crm.yattatecnologia.com/login` e `/entrar` respondem `200` sem `Location` para `/gestor-usuarios/`.
- Bloco 1B permanece necessario para eliminar dependencias Central/Gestor/Portal nas Edge Functions e fluxos Academy/Clinica.

### 13.3 Validacao Supabase read-only executada

Data: 2026-08-12. Projeto remoto confirmado:
`cuzhggjtfamlhdvbzafj`, nome `Yatta Tecnologia`, regiao `sa-east-1`,
status `ACTIVE_HEALTHY`, Postgres `17.6.1.127`.

Escopo executado:

- Listagem de projetos Supabase conectados.
- Inventario metadata de tabelas em `auth`, `public`, `private` e `storage`.
- Inventario remoto de Edge Functions ativas, `verify_jwt`, versoes e hashes.
- Advisors Supabase de seguranca e performance.
- Leitura read-only das Edge Functions sensiveis de identidade: `eva-auth-login`,
  `tenant-users`, `academy-sso-handoff` e `academy-sso`.
- Varredura local de codigo/migrations para `service_role`, Central/Gestor,
  Portal, Academy, Clinica, `pending_reset`, `central_user_id` e helpers de auth.

Limite da primeira rodada:

- Inicialmente o conector Supabase nao expunha `execute_sql`/`SELECT`
  customizado. Em seguida, a ferramenta ficou disponivel e a reconciliacao
  quantitativa read-only foi executada somente com agregados sem PII.
- Nenhum dado sensivel, senha, CPF, email real, token ou secret deve ser emitido
  no relatorio. Usar apenas contagens, hashes, nomes de tabelas/funcoes e
  classificacao de risco.

Achados confirmados:

| ID   | Achado                                                                              | Evidencia                                                                                                                                                                             | Severidade                 | Decisao                                      |
| ---- | ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- | -------------------------------------------- |
| S-01 | `eva-auth-login` remoto existe e esta ativo                                         | Edge Function `eva-auth-login`, `verify_jwt=false`, versao 5, chama `signInWithPassword`, usa `eva_identity_profiles`, bloqueia `pending_reset` com `PASSWORD_RESET_REQUIRED`         | P0 positivo                | `KEEP`                                       |
| S-02 | `eva-auth-login` depende de `service_role` para lookup/rate limit                   | Fonte remoto cria client service para `eva_auth_login_attempts` e `eva_identity_profiles`; manter com guardrails de rate limit, origem, logs sem PII e teste de ambiguidade CPF/email | P1                         | `KEEP`                                       |
| S-03 | Academy ainda nao esta Supabase-only                                                | `academy-sso-handoff` chama `CENTRAL_SSO_SERVICE_URL`, `CENTRAL_API_KEY`, usa `profiles.central_user_id` e retorna URL com `sso_token`                                                | P0                         | `INVESTIGATE_REWRITE`                        |
| S-04 | Funcao legacy `academy-sso` continua ativa                                          | Edge Function remota `academy-sso`, versao 3, tambem chama `CENTRAL_AUTH_URL` e `CENTRAL_API_KEY`                                                                                     | P0                         | `DELETE-CANDIDATE` apos substituto e logs    |
| S-05 | `tenant-users` continua ativa com privilegio amplo                                  | Edge Function remota `tenant-users`, `verify_jwt=true`, usa `service_role` e autoriza por role global `admin` antes de ler membros/perfis                                             | P0/P1                      | `INVESTIGATE_REWRITE`                        |
| S-06 | `admin-create-user` local ainda usa admin global sem empresa obrigatoria            | `supabase/functions/admin-create-user/index.ts` valida apenas role `admin`, lista todos os `profiles`, cria user/profile/role/identity sem escopo de empresa                          | P0/P1                      | `INVESTIGATE_REWRITE`                        |
| S-07 | Helper compartilhado remoto ainda conserva exigencia de Portal em algumas Functions | `_shared/request-security.ts` inclui `x-eva-portal-session` e chama `eva_assert_portal_session_if_enforced` dentro de `requireUser`                                                   | P0 para corte definitivo   | `MERGE` em PR posterior                      |
| S-08 | Supabase advisor reporta RLS desligado em 57 tabelas do schema `private`            | Advisor `rls_disabled` embutido no inventario de tabelas, incluindo finance, org, feature flags, queue, external effects, HR, franchise e legal                                       | P0 seguranca               | `INVESTIGATE` antes de qualquer deploy amplo |
| S-09 | Advisors reportam muitas tabelas com RLS enabled sem policies                       | Security advisors `rls_enabled_no_policy` para tabelas `private` e `public`                                                                                                           | P1                         | `INVESTIGATE` com matriz de acesso           |
| S-10 | Advisors reportam RPCs `SECURITY DEFINER` executaveis por `authenticated`           | Ex.: relatórios, campanhas, email, ERP, finance gateway, approvals e blast operations                                                                                                 | P1/P0 dependendo da funcao | `INVESTIGATE`                                |
| S-11 | Leaked password protection esta desligado                                           | Advisor `auth_leaked_password_protection`                                                                                                                                             | P1                         | `MERGE` configuracao futura                  |
| S-12 | Performance advisors apontam FKs sem indice e policies permissivas duplicadas       | Advisors `unindexed_foreign_keys` e `multiple_permissive_policies`, principalmente em `private.eva_*` e `public.eva_finance_*`                                                        | P2                         | `MERGE` pos-auth                             |

Achados SQL agregados sem PII:

| ID   | Achado                                                                | Evidencia                                                                                                                                             | Severidade                | Decisao                                 |
| ---- | --------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- | --------------------------------------- |
| S-13 | SQL read-only nao encontrou duplicidade CPF/email nem `pending_reset` | `duplicated_cpf_groups=0`, `duplicated_email_groups=0`, `pending_reset_users=0`                                                                       | P0 positivo               | `KEEP` para Bloco 1A                    |
| S-14 | Cobertura Auth/Profile/Identity ainda nao esta 100% reconciliada      | `auth_users_not_deleted=12`, `profiles=11`, `eva_identity_profiles=8`, `profiles_without_auth=2`, `auth_without_profile=3`, `auth_without_identity=4` | P1                        | `INVESTIGATE` no Bloco 1B               |
| S-15 | Legado Central ainda esta amplamente populado                         | `profiles_with_central_user_id=10`, `identity_with_legacy_central_user_id=8`                                                                          | P0 para eliminacao futura | `INVESTIGATE_REWRITE`                   |
| S-16 | Roles/memberships estao quase fechados, mas ainda ha excecao          | `roles_without_auth=1`, `roles_without_active_membership=1`, `active_members_without_auth=0`, `active_members_without_role=0`                         | P1                        | `INVESTIGATE` antes de auth admin amplo |

Interpretacao para o Bloco 1:

- O PR #88 corrige o frontend do login padrao, mas nao elimina sozinho todas as
  dependencias Central/Portal porque Edge Functions remotas e proxy ainda usam
  esse caminho.
- Antes de deploy em producao, o risco maior nao e a tela nova em si; e sim
  cortar Portal/Central enquanto `_shared/request-security.ts`, Academy e
  algumas rotas SSO ainda esperam contratos antigos.
- O caminho mais seguro e fazer o Bloco 1 em dois passos:
  1. Bloco 1A: merge/deploy controlado do login direto, ajuste de proxy/entrada
     publica, rollback e smoke;
  2. Bloco 1B: PR seguinte para remover/neutralizar dependencias Portal/Central nas Edge
     Functions e migrar Academy/Clinica para Supabase Auth.

### 13.4 SQL read-only executado em 2026-08-12

Resultado agregado sem PII:

| Metrica                                   | Valor | Leitura operacional                                                   |
| ----------------------------------------- | ----- | --------------------------------------------------------------------- |
| `auth_users`                              | 12    | Base Supabase Auth real pequena e auditavel                           |
| `auth_users_not_deleted`                  | 12    | Nenhum usuario deletado considerado nos agregados principais          |
| `profiles`                                | 11    | Ha diferenca frente a Auth                                            |
| `profiles_active`                         | 11    | Todos os profiles atuais estao ativos                                 |
| `eva_identity_profiles`                   | 8     | Identidade EVA nao cobre todos os usuarios Auth                       |
| `eva_identity_profiles_active`            | 8     | Todas as identidades EVA atuais estao ativas                          |
| `user_roles`                              | 14    | Ha multiplos papeis por usuario                                       |
| `empresa_members`                         | 14    | Memberships existem, mas nem todos ativos                             |
| `empresa_members_active`                  | 12    | Base ativa de empresas/franquias                                      |
| `profiles_without_auth`                   | 2     | Corrigir/reconciliar antes de limpeza definitiva                      |
| `auth_without_profile`                    | 3     | Corrigir/reconciliar antes de depender de `profiles` como fonte unica |
| `identity_without_auth`                   | 0     | Bom sinal: identidades EVA atuais apontam para Auth                   |
| `auth_without_identity`                   | 4     | Bloco 1B deve completar `eva_identity_profiles`                       |
| `roles_without_auth`                      | 1     | Investigar antes de liberar admin/tenant-users amplo                  |
| `active_members_without_auth`             | 0     | Bom sinal para memberships ativos                                     |
| `roles_without_active_membership`         | 1     | Investigar excecao antes de permissao multiempresa                    |
| `active_members_without_role`             | 0     | Bom sinal para membros ativos                                         |
| `duplicated_cpf_groups`                   | 0     | Nao bloqueia login por CPF no Bloco 1A                                |
| `duplicated_email_groups`                 | 0     | Nao bloqueia login por email no Bloco 1A                              |
| `pending_reset_users`                     | 0     | Fluxo existe, mas nao ha usuario pendente neste snapshot              |
| `profiles_with_central_user_id`           | 10    | Forte sinal de legado Central ainda presente                          |
| `identity_with_legacy_central_user_id`    | 8     | Forte sinal de legado Central ainda presente                          |
| `auth_users_with_role_like_user_metadata` | 0     | Bom sinal: nao ha role/capability em `raw_user_meta_data`             |

Distribuicao de roles/capabilities sem PII:

| Fonte                        | Bucket       | Valor |
| ---------------------------- | ------------ | ----- |
| `crm_empresa_members_active` | `admin`      | 7     |
| `crm_empresa_members_active` | `operator`   | 2     |
| `crm_empresa_members_active` | `seller`     | 3     |
| `eva_identity_role`          | `c_level`    | 2     |
| `eva_identity_role`          | `client`     | 1     |
| `eva_identity_role`          | `master`     | 1     |
| `eva_identity_role`          | `operator`   | 4     |
| `eva_identity_status`        | `active`     | 8     |
| `user_roles`                 | `admin`      | 4     |
| `user_roles`                 | `c_level`    | 3     |
| `user_roles`                 | `client`     | 1     |
| `user_roles`                 | `seller`     | 5     |
| `user_roles`                 | `supervisor` | 1     |

Decisao recomendada:

- Bloco 1A pode seguir para aprovacao de merge/deploy controlado do PR #88,
  desde que o release inclua ajuste de entrada publica/proxy e smoke imediato.
- As divergencias de cobertura (`profiles_without_auth`, `auth_without_profile`,
  `auth_without_identity`) nao devem ser apagadas nem corrigidas diretamente em
  producao nesta etapa. Elas viram backlog P1 do Bloco 1B.
- A presenca de `central_user_id`/`legacy_central_user_id` confirma que a
  eliminacao Central/Gestor ainda precisa de PR proprio e prova de runtime/logs.
- `tenant-users` e `admin-create-user` nao devem ser usados como base de
  permissao administrativa definitiva antes da reescrita tenant-scoped.

### 13.5 Consultas SQL read-only usadas

As consultas abaixo foram executadas ou derivadas nesta rodada e devem continuar
sendo a base de auditoria. Devem retornar apenas contagens/agregados:

```sql
-- 1. Cobertura de identidade Supabase/EVA, sem PII
select 'auth_users' metric, count(*) value from auth.users
union all
select 'profiles', count(*) from public.profiles
union all
select 'identity_profiles', count(*) from public.eva_identity_profiles
union all
select 'user_roles', count(*) from public.user_roles
union all
select 'empresa_members', count(*) from public.crm_empresa_members;

-- 2. Perfis sem auth correspondente
select count(*) as profiles_without_auth
from public.profiles p
left join auth.users u on u.id = p.id
where u.id is null;

-- 3. Auth sem profile correspondente
select count(*) as auth_without_profile
from auth.users u
left join public.profiles p on p.id = u.id
where p.id is null;

-- 4. CPF duplicado em eva_identity_profiles
select count(*) as duplicated_cpf_groups
from (
  select cpf_digits
  from public.eva_identity_profiles
  where cpf_digits is not null and cpf_digits <> ''
  group by cpf_digits
  having count(*) > 1
) duplicated;

-- 5. Email duplicado em eva_identity_profiles
select count(*) as duplicated_email_groups
from (
  select lower(email) email
  from public.eva_identity_profiles
  where email is not null and email <> ''
  group by lower(email)
  having count(*) > 1
) duplicated;

-- 6. Usuarios em pending_reset
select count(*) as pending_reset_users
from public.eva_identity_profiles
where status = 'pending_reset';

-- 7. Roles sem membership de empresa
select count(*) as roles_without_membership
from public.user_roles r
left join public.crm_empresa_members m
  on m.user_id = r.user_id and m.active
where m.user_id is null;

-- 8. Members sem role
select count(*) as members_without_role
from public.crm_empresa_members m
left join public.user_roles r on r.user_id = m.user_id
where m.active and r.user_id is null;

-- 9. Central legacy ainda populado
select count(*) as profiles_with_central_user_id
from public.profiles
where central_user_id is not null;

-- 10. Auth metadata potencialmente insegura para autorizacao
select count(*) as users_with_user_metadata_role_like_keys
from auth.users
where raw_user_meta_data ?| array['role','roles','empresa_id','tenant_id','permissions','capabilities'];
```

Aceite para seguir sem retrabalho:

- Nenhuma duplicidade de CPF/email que possa quebrar login por CPF.
- Nenhum C-Level/franquia/supervisor/vendedor sem rota clara de membership e
  role/capability.
- `pending_reset` conhecido e tratado na comunicacao de reset.
- Academy/Clinica documentadas como dependencias ainda legadas ate PR proprio.
- RLS/SECURITY DEFINER classificados antes de habilitar novas visoes C-Level e
  franquia em producao.

### 13.6 Checkpoint obrigatorio do Bloco 1A

Executar somente apos autorizacao explicita de merge/deploy. Este checkpoint e
restrito ao login padrao EVA/Supabase e entrada publica; nao inclui limpeza
Central/Gestor, deploy de Edge Functions, migrations ou reescrita de RLS.

| Gate               | Obrigatorio                                                                                                                                                      | Bloqueia se                                                           |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| SHA unico          | Registrar SHA do PR aprovado, SHA de `main`, imagem implantavel e cadeia `dominio -> proxy -> porta -> processo/container -> imagem -> SHA -> branch/repo`       | Houver divergencia entre PR, CI, imagem e runtime                     |
| CI no SHA final    | `quality-and-staging` verde no SHA exato aprovado                                                                                                                | CI falhar, estiver pendente ou for de SHA antigo                      |
| Proxy publico      | `/login` e `/entrar` devem abrir o frontend EVA direto                                                                                                           | Qualquer redirect para `/gestor-usuarios/`, Portal ou Gestor Central  |
| Smoke login        | Testar C-Level, perfil operacional, usuario sem permissao/inativo, credenciais invalidas, `PASSWORD_RESET_REQUIRED`, `next` interno e rejeicao de `next` externo | Qualquer perfil acessar tela errada ou permissao indevida             |
| Smoke Edge Auth    | Com sessao emitida por `eva-auth-login` e sem `x-eva-portal-session`, validar rota/dashboard read-only que use Edge Function protegida                           | Qualquer `403 portal_auth_required` ou exigencia Portal no fluxo EVA  |
| Smoke anti-legado  | Confirmar ausencia de chamada/redirecionamento Portal/Central no caminho padrao                                                                                  | Qualquer dependencia antiga aparecer no fluxo padrao                  |
| Fail-closed        | Confirmar que campanhas, WhatsApp, email, ERP, pagamentos, filas, scheduler e provedores externos nao executaram efeito                                          | Qualquer efeito externo ocorrer durante teste                         |
| Rollback preparado | Registrar release anterior, imagem/container anterior, Caddy atual, estado do scheduler, artefatos e procedimento autorizado de restauracao                      | Nao houver alvo anterior saudavel ou procedimento claro               |
| Rollback objetivo  | Definir janela, responsavel e gatilhos: rota errada, falha auth, privilegio indevido, 5xx, efeito externo                                                        | Nao houver criterio de decisao antes do deploy                        |
| Escopo restrito    | Manter `apply_migrations=false` e `deploy_edge_functions=false` neste Bloco 1A                                                                                   | Qualquer migration, Edge Function ou limpeza remota entrar no release |

Decisao de bloqueio:

- Nao avancar para deploy se `/login` ou `/entrar` ainda apontarem para fluxo
  antigo, se o smoke publico nao estiver definido, se nao houver rollback
  verificavel, se a CI nao estiver verde no SHA final ou se houver risco de
  efeito externo.
- A existencia de scripts de rollback no repositorio nao comprova rollback
  operacional. O alvo anterior precisa estar identificado e saudavel no runtime.

### 13.7 Pos-release do Bloco 1A

Data/hora de execucao: 2026-08-12 20:52-21:17 America/Sao_Paulo.

Resumo:

- PR #88 mergeado em `main`.
- Deploy imutavel da EVA executado em producao.
- Portal publico atualizado para direct-EVA.
- Inventario VPS read-only pos-release executado.
- Smoke publico sem credenciais passou para rotas principais.
- Smoke real com credenciais C-Level/franquia/supervisor/vendedor/paciente ainda
  nao foi executado nesta rodada e permanece pendente.

Evidencias de release:

| Item                               | Valor                                                                                  |
| ---------------------------------- | -------------------------------------------------------------------------------------- |
| PR                                 | `#88`                                                                                  |
| Merge commit canonico de `main`    | `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`                                             |
| PR head incorporado                | `6368ef6a842d23a84891cbe35e63c4d7362310d1`                                             |
| Candidatos historicos supersedidos | `8fb8835f3dfb1037ea9404926ad4ee4a81be6b0e`, `14bc74d5ad816aa0aeae29a7cc561c566191415a` |
| CI `main`                          | Run `31652486542`, `quality-and-staging` passou                                        |
| Deploy app/scheduler               | Run `31652889090`, sucesso                                                             |
| `release_sha` deployado            | `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`                                             |
| `apply_migrations`                 | `false`; steps de Supabase ficaram `skipped`                                           |
| `deploy_edge_functions`            | `false`; steps de Edge Functions ficaram `skipped`                                     |
| Portal direct-EVA                  | Run `31653568987`, sucesso                                                             |
| Inventario VPS pos-release         | Run `31653683777`, sucesso                                                             |

Runtime comprovado:

| Papel                       | Container/imagem                                                                         | SHA/release                                | Estado                                                     |
| --------------------------- | ---------------------------------------------------------------------------------------- | ------------------------------------------ | ---------------------------------------------------------- |
| Web EVA                     | `eva-production-8bc68ec4ebcc`, imagem `eva-web:8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9` | `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9` | `healthy`                                                  |
| Scheduler EVA               | `eva-scheduler-8bc68ec4ebcc`, imagem `eva-web:8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`  | `8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9` | `healthy`                                                  |
| Portal publico              | `yatta-cofre-app-eva-unified`, imagem `yatta-cofre-app:direct-eva-443110c9b5a7`          | `443110c9b5a7a42f45a1156f1b31cdc1b29408fa` | `running`                                                  |
| Gestor Central              | `gestorusuarios`, imagem `gestorusuarios:forward-d360b716d4f8`                           | `d360b716d4f8a6859f2afd9cc670d11ad7044ee1` | `running`; ainda legado                                    |
| Release anterior preservado | `eva-production-df8602ea3212`, `eva-scheduler-df8602ea3212-reactive-next`                | `df8602ea3212cfcdb212005f0757ce3e6125995b` | parado apos cutover; disponivel para auditoria/forward-fix |

Cadeia de prova:

```text
crm.yattatecnologia.com
  -> Caddy publico
  -> porta 3000
  -> container eva-production-8bc68ec4ebcc
  -> imagem eva-web:8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9
  -> release/main 8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9
  -> repo yattatecnologia-stack/eva-disparador
  -> env/gates: migrations OFF, Edge Functions OFF, CI verde, deploy workflow verde
  -> logs: workflow 31652889090 e inventario 31653683777
```

Smoke publico sem credenciais:

| Cenario                                  | Resultado | Evidencia                                                                                                |
| ---------------------------------------- | --------- | -------------------------------------------------------------------------------------------------------- |
| `https://crm.yattatecnologia.com/readyz` | `PASS`    | HTTP `200`, `X-Eva-Release: 8bc68ec4ebcc12cd8a1b7dc055e4af3e24ecafc9`, checks `config=ok`, `supabase=ok` |
| `https://crm.yattatecnologia.com/login`  | `PASS`    | HTTP `200`, sem `Location` para `/gestor-usuarios`, HTML nao contem "Sistemas disponiveis"               |
| `https://crm.yattatecnologia.com/entrar` | `PASS`    | HTTP `200`, sem `Location` para `/gestor-usuarios`, HTML nao contem "Sistemas disponiveis"               |
| `https://www.yattatecnologia.com/login`  | `PASS`    | HTTP `302` para `https://crm.yattatecnologia.com/login`, sem `/gestor-usuarios`                          |
| `https://www.yattatecnologia.com/entrar` | `PASS`    | HTTP `302` para `https://crm.yattatecnologia.com/login`, sem `/gestor-usuarios`                          |
| `https://www.yattatecnologia.com/`       | `PASS`    | HTTP `200`, titulo `EVA - Plataforma Yatta`, HTML nao contem "Sistemas disponiveis"                      |

Smoke nao executado nesta rodada:

| Cenario                                                 | Status     | Motivo                                                                |
| ------------------------------------------------------- | ---------- | --------------------------------------------------------------------- |
| C-Level entra direto na EVA                             | `PENDENTE` | Exige credencial/perfil real ou usuario de smoke autorizado           |
| Franquia/supervisor/vendedor recebem apenas suas visoes | `PENDENTE` | Exige credenciais/perfis reais                                        |
| Usuario sem permissao/inativo bloqueado                 | `PENDENTE` | Exige usuario de smoke controlado                                     |
| `PASSWORD_RESET_REQUIRED` em producao                   | `PENDENTE` | Snapshot SQL indica `pending_reset_users=0`; precisa usuario de teste |
| Edge Auth sem `x-eva-portal-session`                    | `PENDENTE` | Exige sessao Supabase real emitida por `eva-auth-login`               |
| Efeitos externos OFF com usuario real                   | `PENDENTE` | Nao foi feito login real nem chamada mutante                          |

Decisao:

- Bloco 1A esta concluido para merge, deploy imutavel, entrada publica e smoke
  publico sem credenciais.
- Bloco 1A nao deve ser considerado totalmente encerrado para negocio ate haver
  smoke real autenticado com perfis C-Level, operacional e sem permissao.
- Bloco 1B permanece aberto e nao deve ser diluido no sucesso do 1A.

Bloqueios mantidos para Bloco 1B:

- `_shared/request-security.ts` ainda conserva exigencia/compatibilidade de
  Portal em algumas Edge Functions.
- Academy ainda depende de `academy-sso-handoff`, `academy-sso`,
  `central_user_id`, `CENTRAL_API_KEY` e `sso_token`.
- `tenant-users` e `admin-create-user` precisam reescrita tenant-scoped.
- Reconciliar `auth.users`, `profiles`, `eva_identity_profiles`, roles e
  memberships.
- Legado `central_user_id`/`legacy_central_user_id` continua populado.
- RLS, policies e RPCs `SECURITY DEFINER` continuam como frente de seguranca.
