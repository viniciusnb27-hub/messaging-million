# EVA Flow — ambientes do Celomar (testes e produção)

Este guia explica como subir o ambiente de **testes** do EVA Flow para o
Celomar, quais segredos cadastrar, como ligar o webhook do Asaas, como trocar a
chave de teste pela do Celomar e como criar o projeto de **produção** depois.

Contratos de nomes e formatos: `docs/28_FLOW_CELOMAR_CONTRATOS.md`.
Caminhos relativos a `products/super-gestor/`.

## 1. Visão geral

| item             | testes                                         | produção (depois)                              |
| ---------------- | ---------------------------------------------- | ---------------------------------------------- |
| Projeto Supabase | "EVA Flow", ref `roubjeptwytkdxzgvbfh`         | projeto novo, criado só após validar os testes |
| URL              | `https://roubjeptwytkdxzgvbfh.supabase.co`     | `https://<ref-prod>.supabase.co`               |
| Tenant           | `celomar-patrimonio`                           | `celomar-patrimonio`                           |
| Gateway          | Asaas (`payments.gateway = ASAAS`)             | Asaas                                          |
| Chave Asaas      | temporária da MobiMedical, como segredo        | do Celomar, no Vault do parceiro               |
| `APP_ENV`        | `staging`                                      | `production`                                   |
| Front            | `deploy/.env.celomar-test`                     | `deploy/.env.celomar-prod`                     |
| Dados            | fictícios (`scripts/supabase-seed-celomar.sh`) | reais, por importação aprovada                 |

Arquivos desta frente:

- `tenants/celomar-patrimonio.json`: tenant com foco em veículos, Asaas em SANDBOX.
- `config/tenants/celomar-patrimonio/business-rules.json` e
  `config/celomar/business-rules.v1.json`: juros, multa e mora **por cobrança**.
- `supabase/config.toml`: `verify_jwt` de cada Edge Function.
- `deploy/.env.celomar-test.example`, `deploy/docker-compose.celomar.yml`,
  `deploy/web-celomar.Dockerfile`: publicação do front.
- `scripts/supabase-deploy.sh`: link, migrations, Edge Functions e lista de segredos.
- `scripts/supabase-seed-celomar.sh` + `scripts/supabase-seed-celomar.mjs`:
  dados de teste fictícios.

## 2. Tenant Celomar

Módulos ligados: `dashboard`, `customers`, `contracts`, `billing`, `assets`,
`vehicle_sales`, `vehicle_rentals`, `asset_expenses`, `receivable_schedules`,
`public_payment_portal`, `client_portal`, `integrations`, `imports`, `reports`,
`audit`, `settings`, `customer_360`, `notifications`, `document_builder`,
`universal_billing`.

**Locação de imóveis desligada.** Para religar, acrescente `"property_leases"`
em `modules` de `tenants/celomar-patrimonio.json`, rode
`pnpm client:celomar:validate` e provisione de novo
(`PROVISION_DRY_RUN=false pnpm client:celomar:provision`). As regras de imóveis
continuam nos arquivos de regras com `moduleEnabled: false`.

Campos ainda **A_DEFINIR** (lista também em `metadata.pendingDefinitions`):

- `organization.legalName` (razão social) e `organization.taxId` (CNPJ);
- `branding.supportEmail` e `branding.supportPhone`;
- `initialAdmin.email` (enquanto for `A_DEFINIR`, o provisionamento não convida ninguém);
- chave Asaas de produção do Celomar;
- aprovação de contratos, preços, padrões de juros e migração de dados.

Paglog fica habilitada em modo `FAKE`: é a alternativa de gateway que o
administrador pode escolher na tela de Integrações. O portal público exige que
o gateway escolhido esteja habilitado.

O gateway efetivo de cada organização fica em `organization_payment_settings`.
Organização sem linha nessa tabela é tratada como `PAGLOG`. Por isso o seed
do Celomar (`scripts/supabase-seed-celomar.mjs`) grava `ASAAS`/`SANDBOX` com
`command_set_payment_gateway` logo depois de provisionar o tenant. O campo
`payments.gateway` do tenant JSON serve de padrão para a tela enquanto não há
linha gravada.

## 3. Juros, multa e mora por cobrança

Seguem a seção 2 do `docs/28`: os termos são informados em cada venda, locação
ou cobrança e gravados como snapshot no plano de recebíveis. Os arquivos de
regras só trazem **padrões sugeridos** (`chargeTerms.suggestedDefaults`), que a
tela usa para pré-preencher e o operador pode alterar:

| tipo               | juros a.m.     | método | multa | mora a.m. | carência |
| ------------------ | -------------- | ------ | ----- | --------- | -------- |
| venda parcelada    | 1,99% (199 bp) | PRICE  | 2%    | 1%        | 0        |
| locação de veículo | 0              | LINEAR | 2%    | 1%        | 0        |
| cobrança avulsa    | 0              | LINEAR | 2%    | 1%        | 0        |

Status: `SUGGESTION_PENDING_CLIENT_APPROVAL`. O Celomar precisa aprovar os
padrões antes da produção.

## 4. Subir o ambiente de testes

Pré-requisitos: Node 22 + pnpm, Supabase CLI, Docker (para o front) e acesso
ao projeto "EVA Flow" no Supabase.

### 4.1 Banco e Edge Functions

```bash
cd products/super-gestor
export SUPABASE_ACCESS_TOKEN=...   # token pessoal (supabase.com > Account > Access Tokens)
export SUPABASE_DB_PASSWORD=...    # senha do banco do projeto
scripts/supabase-deploy.sh roubjeptwytkdxzgvbfh --dry-run   # mostra o que fará
scripts/supabase-deploy.sh roubjeptwytkdxzgvbfh             # pede o ref para confirmar
```

O script faz `supabase link`, `supabase db push` (com `--dry-run` antes), deploy
de **todas** as pastas de `supabase/functions` (menos `_shared`) e no fim lista
os segredos esperados marcando `ok` / `FALTA` pelo **nome** (nunca lê valores).
Opções: `--skip-db`, `--skip-functions`, `--yes`.

`verify_jwt` vem de `supabase/config.toml`:

- `false`: webhooks (`asaas-webhook`, `paglog-webhook`, `signature-webhook`,
  `mobimedical-webhook`, `eva-sales-intent`), entradas públicas
  (`public-payment-portal`, `public-onboarding`, `tenant-runtime`, `health`,
  `public-showcase`) e
  workers internos (`integration-worker`, `outbox-worker`,
  `notification-worker`, `workflow-worker`, `scheduled-jobs-worker`), que
  autenticam no código (token do provedor, OTP ou
  `Authorization: Bearer INTERNAL_API_HMAC_SECRET`); e `rental-operations`,
  porque a ação `run-schedule` é chamada pelo agendador com esse Bearer, sem
  JWT (as demais ações validam o JWT do usuário no código);
- `true`: `asset-operations`, `company-lookup`, `manual-customer`,
  `receivable-operations`, `vehicle-inventory`, `celomar-import`, `contract-data`.

Função nova sem entrada no `config.toml` fica com `verify_jwt = true`.

### 4.2 Segredos

Crie um arquivo **fora do repositório**, por exemplo `~/eva-flow-teste.env`,
com uma linha `NOME=valor` por segredo, e rode:

```bash
supabase secrets set --project-ref roubjeptwytkdxzgvbfh --env-file ~/eva-flow-teste.env
rm ~/eva-flow-teste.env
```

| segredo                                                                              | valor no projeto de testes                                                                                                                      |
| ------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `APP_ENV`                                                                            | `staging` (o portal não devolve o código de acesso; só devolve com `APP_ENV` `local`, `test` ou `development` e `PUBLIC_PAYMENT_DEMO_OTP=true`) |
| `DATA_ENCRYPTION_KEY`                                                                | 32 bytes aleatórios em base64 (`openssl rand -base64 32`)                                                                                       |
| `PUBLIC_PAYMENT_SECURITY_PEPPER`                                                     | 32 bytes aleatórios                                                                                                                             |
| `INTERNAL_API_HMAC_SECRET`                                                           | 32 bytes aleatórios                                                                                                                             |
| `ASAAS_API_KEY`                                                                      | chave temporária da MobiMedical (cadastrada pelo próprio usuário)                                                                               |
| `ASAAS_ENVIRONMENT`                                                                  | `SANDBOX` se a chave for de sandbox; ver aviso abaixo                                                                                           |
| `ASAAS_WEBHOOK_TOKEN`                                                                | token aleatório; o mesmo vai no painel do Asaas                                                                                                 |
| `PAGLOG_MODE`, `EVA_MODE`, `NOTIFICATION_MODE`, `SIGNATURE_MODE`, `MOBIMEDICAL_MODE` | `fake`                                                                                                                                          |
| `EVA_WEBHOOK_SECRET`                                                                 | aleatório (exigido pelo `eva-sales-intent`)                                                                                                     |

`SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` são injetados
pelo Supabase e não podem ser cadastrados. A lista completa, com os opcionais,
sai no fim do `scripts/supabase-deploy.sh`.

**Aviso sobre a chave temporária.** Chaves Asaas de sandbox começam com
`$aact_hmlg_` e de produção com `$aact_prod_` (confira só o prefixo, sem colar a
chave em lugar nenhum). `ASAAS_ENVIRONMENT` precisa bater com a chave. Se a
chave da MobiMedical for de produção, toda cobrança de teste é **real** e cai na
conta da MobiMedical: use valores mínimos, cancele as cobranças depois e
prefira uma chave de sandbox.

Regras: nenhum segredo em código, commit, log, issue ou chat; o arquivo `.env`
local é apagado depois do `secrets set`; o arquivo do front só tem valores públicos.

### 4.3 Webhook do Asaas

No painel do Asaas da conta dona da chave (sandbox: `https://sandbox.asaas.com`),
em **Integrações > Webhooks**, crie um webhook:

- URL: `https://roubjeptwytkdxzgvbfh.supabase.co/functions/v1/asaas-webhook`
- Token de autenticação: o mesmo valor de `ASAAS_WEBHOOK_TOKEN` (o Asaas envia no
  cabeçalho `asaas-access-token`);
- Versão da API: v3; fila de sincronização ligada; tipo de envio sequencial;
- Eventos: os de cobrança (`PAYMENT_CREATED`, `PAYMENT_UPDATED`,
  `PAYMENT_CONFIRMED`, `PAYMENT_RECEIVED`, `PAYMENT_OVERDUE`, `PAYMENT_DELETED`,
  `PAYMENT_REFUNDED` e demais `PAYMENT_*`).

Como a conta é da MobiMedical, o webhook recebe eventos de **todas** as
cobranças dessa conta. O Flow só reconhece as que têm
`externalReference = flow:<organization_id>:<receivable_installment_id>`; as
demais são registradas e ignoradas. Remova esse webhook da conta MobiMedical
quando trocar pela chave do Celomar.

O webhook grava o evento na inbox; quem aplica o pagamento é o
`integration-worker`. Agende os workers (Supabase Cron ou cron externo) com
`POST https://<ref>.supabase.co/functions/v1/<worker>` e cabeçalho
`Authorization: Bearer <INTERNAL_API_HMAC_SECRET>`, guardando esse valor no
Vault do projeto, não no SQL do agendamento.

Workers a agendar e o que cada um faz no Celomar:

| worker                                            | frequência sugerida | faz                                                                                                                                                                      |
| ------------------------------------------------- | ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `integration-worker`                              | 1 min               | aplica os eventos do webhook do Asaas (baixa de pagamento, exclusão, estorno)                                                                                            |
| `outbox-worker`                                   | 1 min               | segunda via assíncrona, notificações e cancelamento no Asaas da caução cancelada (evento `CHARGE_CANCELLATION_REQUESTED`)                                                |
| `scheduled-jobs-worker`                           | 5 min               | jobs da tabela `scheduled_jobs`: recebíveis de ativos, régua de cobrança (`RUN_COLLECTION_CADENCE`) e reservas vencidas (`EXPIRE_VEHICLE_RESERVATIONS`, de hora em hora) |
| `rental-operations` (`{"action":"run-schedule"}`) | 1 vez ao dia        | calendário semanal da locação, bloqueio por atraso e fechamento de acertos                                                                                               |
| `notification-worker`, `workflow-worker`          | 1 min               | entrega de mensagens e ações declarativas                                                                                                                                |

Comportamentos ligados a esses workers (migration `202610170022`):

- **Reserva de estoque vencida**: o job `EXPIRE_VEHICLE_RESERVATIONS` nasce para
  toda organização com recebíveis de ativos e libera, no fuso da organização,
  as reservas com `reserved_until` anterior a hoje (o veículo volta a
  `AVAILABLE`, com evento no histórico). Reserva com contrato em rascunho ou
  aguardando assinatura não é liberada.
- **Caução cancelada no acerto final da locação**: quando a devolução cancela
  uma parcela de caução já emitida, cada cobrança aberta dela vira um evento
  no outbox. O `outbox-worker` consulta a cobrança no Asaas: aberta e sem
  pagamento (`PENDING`/`OVERDUE`) é cancelada no Asaas e depois no Flow; já
  excluída no Asaas, só no Flow; cobrança que nunca chegou ao gateway, só no
  Flow. Cobrança paga ou em análise no Asaas não é cancelada: o evento vai para
  `dead_letter_events` para revisão. Cobrança emitida pela Paglog não entra no
  outbox: o aviso do acerto pede o cancelamento manual no gateway.
- **Segunda via**: para venda e locação de veículo o portal mostra modelo,
  placa mascarada (`RTA-**21`, decifrada no servidor) e "parcela N de M" quando
  o plano tem quantidade fixa.

### 4.4 Tenant e dados de teste

```bash
export SUPABASE_ANON_KEY=...           # chave pública do projeto
export SUPABASE_SERVICE_ROLE_KEY=...   # só no terminal; não gravar em arquivo
scripts/supabase-seed-celomar.sh --project-ref roubjeptwytkdxzgvbfh
```

O script:

1. gera CSVs sintéticos com `scripts/generate-celomar-demo.mjs` em
   `.generated/celomar-seed/`;
2. provisiona o tenant (`PROVISION_DRY_RUN=false pnpm tenant:provision`);
3. cria o operador de testes `operador.teste@celomar.example.test` (papel OWNER,
   via `app_metadata` `tenant_slug`/`tenant_role`, que só o service_role grava;
   se ele já existe, por convite do backend). Sem `SEED_OPERATOR_PASSWORD`,
   usa uma senha aleatória só nesta execução; para entrar na tela depois,
   redefina a senha pelo painel do Supabase (Authentication > Users);
4. grava o gateway do tenant como Asaas em SANDBOX chamando
   `public.command_set_payment_gateway` com service_role
   (`{organizationId, gateway: "ASAAS", asaasEnvironment: "SANDBOX"}`).
   Organização sem linha em `organization_payment_settings` é tratada como
   PAGLOG pelo roteamento, então esse passo é obrigatório; sem
   `SUPABASE_SERVICE_ROLE_KEY` o seed avisa e não grava;
5. grava pela Edge Function `asset-operations` (mesmo caminho da tela):
   clientes com CPF sintético válido, veículos, 6 vendas parceladas com juros
   (1,49% a 2,49% a.m., PRICE, e uma sem juros, LINEAR), 1 venda à vista e
   4 locações semanais para motoristas de aplicativo (Uber/99), todas com
   multa 2% e mora 1% a.m.; ativa os contratos criados.

Quantidades: `SEED_VEHICLE_SALES`, `SEED_CASH_SALES`, `SEED_VEHICLE_RENTALS`.
As chaves de idempotência são fixas, então rodar de novo não duplica.
Até as frentes 6 (juros no backend) e 4 (roteamento) entrarem, os campos de
juros são aceitos mas ainda não geram o cronograma PRICE.

Modo local (Supabase CLI + Docker, recria o banco local com
`scripts/client-celomar-bootstrap.sh`): `scripts/supabase-seed-celomar.sh --local`
com `supabase functions serve` rodando em outro terminal.

Observação: `tenant:validate`/`tenant:provision` regravam
`apps/web/src/config/tenant.generated.json` com o tenant usado. Não commite
essa alteração por engano.

### 4.5 Front

```bash
cp deploy/.env.celomar-test.example deploy/.env.celomar-test
# preencha VITE_SUPABASE_ANON_KEY e CELOMAR_HOST
docker compose --env-file deploy/.env.celomar-test -f deploy/docker-compose.celomar.yml up -d --build
```

- `deploy/.env.celomar-test` é ignorado pelo git (`.env.*`); só o `.example` é versionado.
- `deploy/web-celomar.Dockerfile` gera a configuração do tenant a partir de
  `tenants/celomar-patrimonio.json` antes do build e aceita
  `VITE_TENANT_RUNTIME_URL` (configuração lida do banco pela função `tenant-runtime`).
- O host é parametrizado (`CELOMAR_HOST`, `CELOMAR_ROUTER_NAME`,
  `CELOMAR_ROUTER_PRIORITY`, `COMPOSE_PROJECT_NAME`), então testes e produção
  convivem na mesma VPS com Traefik/Easypanel.
- Em Supabase > Authentication > URL Configuration, cadastre
  `https://<CELOMAR_HOST>` como Site URL e `https://<CELOMAR_HOST>/**` em
  Redirect URLs (o `[auth]` do `config.toml` vale só para o ambiente local).

### 4.6 App do Celomar na máquina (vite dev)

O app web escolhe a configuração inicial do tenant por `VITE_TENANT_PROFILE`:
`cruzeiro` (padrão, `apps/web/src/config/tenant.generated.json`), `flow`
(`tenants/eva-flow.json`) ou `celomar` (`tenants/celomar-patrimonio.json`,
sem precisar regravar o `tenant.generated.json`).

Modo mock (dados de demonstração, sem Supabase):

```bash
cd products/super-gestor
VITE_TENANT_PROFILE=celomar VITE_USE_MOCKS=true pnpm dev
# PowerShell:
#   $env:VITE_TENANT_PROFILE="celomar"; $env:VITE_USE_MOCKS="true"; pnpm dev
```

Abre em `http://127.0.0.1:5173`. `pnpm dev` sobe o app e a API mock; só o
app: `pnpm dev:web`.

Apontando para o Supabase de **testes** (dados fictícios do seed da seção 4.4):

```bash
cd products/super-gestor
VITE_TENANT_PROFILE=celomar VITE_USE_MOCKS=false VITE_TENANT_SLUG=celomar-patrimonio VITE_SUPABASE_URL=https://roubjeptwytkdxzgvbfh.supabase.co VITE_SUPABASE_ANON_KEY=<chave pública do projeto> VITE_TENANT_RUNTIME_URL=https://roubjeptwytkdxzgvbfh.supabase.co/functions/v1/tenant-runtime pnpm dev:web
```

Em vez das variáveis no terminal, dá para gravar as mesmas linhas em
`apps/web/.env.local` (ignorado pelo git). Só entram valores públicos: nunca
coloque service_role ou chave do Asaas nesse arquivo. Entre com o operador de
testes (`operador.teste@celomar.example.test`, senha definida no seed ou
redefinida no painel). Sem `VITE_TENANT_RUNTIME_URL`, o app usa só o JSON do
tenant, sem ler os módulos do banco.

A minuta de contrato (botão "Contrato" em vendas e locações) usa a Edge
Function `contract-data`, que decifra no servidor placa, Renavam, chassi,
CPF/CNPJ, CNH e endereço e registra o acesso em `audit_logs` (`EXPORT`,
origem `CONTRACT_DATA`). Ela exige permissão `contracts.read`,
`contracts.write` ou `assets.read` na organização do acordo e a mesma
`DATA_ENCRYPTION_KEY` que cifrou os dados. Se a função falhar, a minuta sai
com placa e CPF mascarados e sem Renavam.

### 4.7 Conferência rápida

- `GET https://roubjeptwytkdxzgvbfh.supabase.co/functions/v1/health` responde 200;
- `GET .../functions/v1/tenant-runtime?slug=celomar-patrimonio` devolve o tenant;
- login com o operador de testes mostra vendas, locações e recebíveis;
- emitir uma cobrança de teste cria a cobrança no Asaas com `fine`/`interest`;
- pagar no sandbox do Asaas gera evento no webhook e baixa a parcela após o worker.

## 5. Trocar a chave de teste pela do Celomar

1. O Celomar cria a conta Asaas (ou fornece a existente) e gera a chave de API.
   Primeiro sandbox, depois produção.
2. Caminho preferido (depois da frente 3/5): o administrador do Celomar cadastra
   a chave na tela de **Integrações**. Ela vai para o Vault como
   `flow_asaas_api_key:<organization_id>` (e o token como
   `flow_asaas_webhook_token:<organization_id>`), e a tela marca
   `asaas_key_configured`. A chave do parceiro tem prioridade sobre o fallback.
3. Alternativa só para testes: trocar o fallback com
   `supabase secrets set --project-ref <ref> --env-file <arquivo-fora-do-repo>`
   contendo `ASAAS_API_KEY`, `ASAAS_ENVIRONMENT` e `ASAAS_WEBHOOK_TOKEN` novos.
4. Configure o webhook (seção 4.3) na conta Asaas **do Celomar** com um token novo.
5. Remova o webhook do Flow da conta MobiMedical e retire a chave da MobiMedical
   do projeto: `supabase secrets unset --project-ref <ref> ASAAS_API_KEY`
   (quando a chave do Celomar já estiver no Vault) ou sobrescreva-a.
6. Cancele no Asaas da MobiMedical as cobranças de teste que ficaram abertas.
7. Na tela de Integrações, confira gateway `ASAAS`, ambiente certo e chave configurada.

## 6. Criar o projeto de produção (depois de validar os testes)

1. Supabase > New project: organização da Yatta, região `South America (São Paulo)`,
   senha forte do banco guardada no cofre de senhas. Anote o novo ref.
2. `scripts/supabase-deploy.sh <ref-prod> --dry-run` e depois sem `--dry-run`.
3. Segredos **novos** (nunca reaproveite os de testes): `APP_ENV=production`,
   `DATA_ENCRYPTION_KEY`, `PUBLIC_PAYMENT_SECURITY_PEPPER`,
   `INTERNAL_API_HMAC_SECRET`, `EVA_WEBHOOK_SECRET`, modos `fake` dos provedores
   não usados. A chave Asaas de produção do Celomar entra pelo Vault (seção 5);
   `ASAAS_ENVIRONMENT=PRODUCTION`.
4. Preencha os `A_DEFINIR` do tenant (razão social, CNPJ, e-mail e telefone de
   suporte, e-mail do administrador, domínios), troque
   `integrations.asaas.mode` para `PRODUCTION` só depois da aprovação e
   `businessConfig.productionSalesBlocked` conforme o gate de produção
   (`docs/24_PRODUCTION_GATE.md`).
5. Provisione: `SUPABASE_URL=https://<ref-prod>.supabase.co`
   `SUPABASE_SERVICE_ROLE_KEY=...` `PROVISION_DRY_RUN=false pnpm client:celomar:provision`.
   Com `initialAdmin.email` real, o provisionamento grava um convite OWNER em
   `public.organization_invitations` (válido por 7 dias, uso único) e o
   administrador recebe o convite do Auth por e-mail; o papel é concedido quando
   ele confirma o e-mail. Vínculo e papel nunca vêm do `user_metadata`
   (editável pelo usuário; ver migration 202610170023).
6. **Não rode o seed de dados fictícios em produção.** Dados reais entram pela
   importação aprovada (`imports`), com amostra validada antes.
7. Front: `deploy/.env.celomar-prod` copiado do exemplo de testes, com
   `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` e `VITE_TENANT_RUNTIME_URL` do
   projeto novo, `CELOMAR_HOST` final, `CELOMAR_ROUTER_NAME=eva-flow-celomar` e
   `COMPOSE_PROJECT_NAME=eva-flow-celomar`; `docker compose --env-file
deploy/.env.celomar-prod -f deploy/docker-compose.celomar.yml up -d --build`.
8. Auth URL Configuration com o domínio final; webhook do Asaas de produção
   apontando para `https://<ref-prod>.supabase.co/functions/v1/asaas-webhook`;
   agendamento dos workers.
9. Faça um pagamento real de valor mínimo de ponta a ponta antes de liberar.

O projeto de testes continua existindo para homologar novas versões antes de
publicá-las em produção.
