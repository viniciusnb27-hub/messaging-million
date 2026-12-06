# Disparo WhatsApp oficial (contas BM da Meta): Eva → Messaging Million

Branch `feat/eva-disparo-bm-oficial`, 05/12/2026. Documento de revisão técnica.

## Resumo

A Eva passa a disparar campanhas pelos números oficiais das nossas contas BM (WhatsApp Cloud API), usando o Messaging Million como fila de envio. Antes, número oficial era barrado do disparo em massa por decisão do dono (26/10). Essa regra foi revogada, e o canal oficial nasce desligado por flag.

- **Eva**: continua dona da campanha e de todas as travas de conformidade. Escolhe template, variáveis e número, e entrega o contato ao Messaging Million.
- **Messaging Million**: guarda os tokens das BMs, respeita a velocidade de cada número e o teto diário de cada BM, envia à Meta e trata retentativas e estados ambíguos.
- **Volume inicial**: cerca de 4 mil por dia, subindo conforme a Meta libera. O teto diário é configurável por BM sem deploy.

Nada foi publicado, nenhuma migration foi aplicada e nenhum segredo foi criado.

## Fluxo

```
Eva (blast-processor, a cada tique do blast-cron)
  │  travas de sempre: membro ativo, janela 8-20, LGPD, opt-out, blacklist,
  │  cliente/cancelado, duplicado, segmento, teto de contato, autorização,
  │  meta diária da campanha
  │  campanha channel = 'meta_official'?
  ▼
POST /v1/messages  (senderId = phone_number_id, template preenchido, expira 20h BRT)
  ▼
Messaging Million: messages + outbox (mesma transação) → fila (SQS) → worker
  │  remetente pausado?               → adia 10 min, sem gastar tentativa
  │  velocidade global + do número     → reserva no Postgres
  │  teto diário da BM (24h móveis)    → adia até liberar, sem gastar tentativa
  ▼
Graph API /{phone_number_id}/messages com o token da BM do número
  ▼
Webhook da Meta → Eva (whatsapp-cloud-webhook)
  ├─ repassa o corpo cru e a assinatura → Messaging Million /webhooks/whatsapp
  └─ biz_opaque_callback_data (= id no MM) → atualiza o contato da campanha
Reconciliação: a cada tique, a Eva consulta no MM (POST /v1/messages/lookup) os
contatos sem confirmação há mais de 15 min (pega EXPIRED/FAILED/UNKNOWN).
```

## Decisões de desenho (pontos para revisar)

1. **Tokens só no Messaging Million**, em `META_BM_TOKENS` (JSON `{"bm_key":"token"}`), nunca no banco nem na Eva. A Eva guarda apenas o `bm_key` de cada número. A sincronização de templates de WABAs de outras BMs também passa pelo MM (`GET /v1/meta/senders/{id}/templates`, somente leitura).
2. **Teto diário por BM**, não por número: a Meta conta destinatários únicos em 24 h móveis por portfólio. A tabela `meta_bm_recipient_usage` grava um registro por BM e destinatário. Repetir para o mesmo destinatário dentro da janela não consome outra unidade. A reserva é serializada com `FOR UPDATE` na linha da BM. Ao atingir o teto, a mensagem volta para `RETRY` com `attempt_count` devolvido (`MessageStore.defer`), então esperar capacidade nunca esgota `MAX_ATTEMPTS`.
3. **Prazo = 20h do dia (BRT)**: o que não sair até o fim da janela dura expira no MM e nunca chega fora do horário. Efeito colateral: o prazo faz parte da chave idempotente. Se a Eva repetir a entrega no dia seguinte (após falha de rede), o MM responde conflito, e a Eva marca o contato como `delivery_unknown` (só da 2ª tentativa em diante).
4. **Webhook único na Eva**: a Meta continua chamando a Eva, que já trata respostas, custos e templates. A Eva repassa o corpo com a assinatura original. O MM valida contra `META_APP_SECRET` + `META_APP_SECRETS` (vários apps, um por BM). Se o repasse falhar, o webhook não cai, e a reconciliação por lookup cobre a lacuna.
5. **Campanha oficial nunca vai para o eva-queue**: a constraint `blast_campaigns_official_shape_check` exige `queue_kernel_enabled = false` quando `channel = 'meta_official'`. Só o `blast-processor` processa.
6. **Número estável por contato** (hash do id): uma repetição cai no mesmo número e o MM a reconhece como a mesma mensagem.
7. **Compatibilidade**: `senderId` é opcional na API. Sem ele, vale o remetente único de antes (`META_PHONE_NUMBER_ID`). O piloto Meta e o RCS continuam iguais. A Edge publicada antes da migration segue 100% UAZAPI (coluna `channel` ausente = `uazapi`).

## Messaging Million (Java)

| Arquivo | O que muda |
| --- | --- |
| `db/migration/V4__meta_business_accounts.sql` | Tabelas `meta_business_accounts` (bm_key, daily_limit, enabled), `meta_senders` (phone_number_id, bm_key, waba_id, msg/s, path, enabled), `meta_bm_recipient_usage`; coluna `messages.sender_id` (FK) |
| `sender/SenderRegistry.java` | Cadastro de BMs e números; `reserveDaily` (teto 24 h móveis por BM) |
| `sender/BmTokens.java` | Lê `META_BM_TOKENS`; nunca repete o valor em erro ou log |
| `gateway/MultiSenderMetaGateway.java` | Escolhe número e token por mensagem; cache de 15 s do cadastro; sem token → `PERMANENT BM_TOKEN_MISSING` |
| `gateway/MetaTemplateClient.java` | Lista templates da WABA (GET, paginado, sem redirect) |
| `gateway/ProviderGateway.java` | Método `send(..., senderId)` com default (sem quebrar Mock/RCS) |
| `Pipeline.java` / `PipelineRunner.java` | Velocidade por número (`RATE_SCOPE:sender:<id>`), pausa por número/BM, teto diário antes da chamada externa |
| `store/MessageStore.java` | Grava e compara `sender_id` na idempotência; `defer` (devolve tentativa); `lookup` em lote |
| `Api.java` | `senderId` no lote; template por destinatário (só variáveis, mesmo nome/idioma); endpoints abaixo; webhook com vários segredos |
| `Configuration.java`, `WebhookSecrets.java`, `application.yml` | `META_BM_TOKENS`, `META_APP_SECRETS`; `META_PHONE_NUMBER_ID` deixa de ser obrigatório quando há BMs |

### Endpoints novos (todos com `X-API-Key`)

| Endpoint | Uso |
| --- | --- |
| `PUT /v1/meta/accounts/{bmKey}` | `{"displayName","dailyLimit","enabled"}`: cria/ajusta BM e teto diário |
| `GET /v1/meta/accounts` | BMs com `usedLast24h` e `tokenConfigured` |
| `PUT /v1/meta/senders/{phoneNumberId}` | `{"bmKey","wabaId","displayPhoneNumber","messagesPerSecond","messagePath","enabled"}` |
| `GET /v1/meta/senders` | Números cadastrados |
| `GET /v1/meta/senders/{id}/templates` | Templates da WABA com o token da BM (somente leitura) |
| `POST /v1/messages/lookup` | `{"ids":[...]}`: status de até 500 mensagens |

`POST /v1/messages` com `senderId` desconhecido, ou com BM sem token no modo `meta`, responde 422.

## Eva

| Arquivo | O que muda |
| --- | --- |
| `supabase/migrations/20261205120000_eva_disparo_oficial_bm.sql` | Flag `eva.disparo_oficial` (OFF); finalidade `disparo` e `bm_key` no número oficial (patch das RPCs de cadastro/finalidade/visão geral); `blast_campaigns.channel`, `official_template_id`, `official_variables`, `official_device_ids`; `blast_contacts.official_*`; pause_code `official_config`; RPCs abaixo |
| `_shared/providers/messaging-million.ts` | Adaptador do MM (enqueue, lookup, templates, repasse de webhook), respostas validadas com Zod |
| `_shared/blastOfficial.ts` | Regras puras: valida configuração, monta template com variáveis, escolhe número, prazo 20h BRT |
| `blast-processor/index.ts` | Lê o canal por campanha (tolerante à coluna ausente; falha fechada em outro erro); campanha oficial pula a exigência de abertura do agente e o lint; depois de todas as travas, entrega ao MM em vez de sortear chip; reconciliação ao fim do lote |
| `whatsapp-cloud-webhook/index.ts` | Vários app secrets (`WHATSAPP_CLOUD_APP_SECRETS`); repasse ao MM; status do contato da campanha por `biz_opaque_callback_data` |
| `whatsapp-cloud-templates/index.ts` | WABA com número de BM sincroniza pelo MM; as outras seguem pelo token de sempre |
| `_shared/providers/whatsapp-meta-cloud*.ts` | `bizOpaqueCallbackData` no status; normalização de templates exportada |
| `CampaignOfficialChannelCard.tsx` + `official-dispatch-client.ts` | Cartão "Canal de envio" no detalhe da campanha: template aprovado, variáveis `{{n}}`, números; só o dono e só com a campanha parada |
| `WhatsAppOfficialCard.tsx` + `whatsapp-official-client.ts` | Finalidade "Disparo de campanha" e campo BM por número |

### RPCs novas

| RPC | Quem chama | Segurança |
| --- | --- | --- |
| `eva_blast_official_config(campaign)` | blast-processor | DEFINER, só `service_role` |
| `eva_blast_official_record_status(message, status, error)` | webhook e reconciliação | DEFINER, só `service_role`; só avança; falha não sobrescreve entregue/lido |
| `eva_blast_official_options(campaign)` | tela | DEFINER, `integrations.read` conferido por dentro |
| `eva_blast_official_configure(...)` | tela | DEFINER, dono C-Level; campanha parada; template APPROVED da empresa; nº de variáveis = template; números da mesma WABA com BM |
| `eva_whatsapp_official_set_bm(device, bm, reason)` | tela | DEFINER, dono C-Level, auditado |
| `eva_whatsapp_official_sync_senders(empresa)` | Edge de templates | DEFINER, dono C-Level + flag `eva.whatsapp_cloud` |

## Configuração

**Messaging Million**: `MESSAGING_MODE=meta`, `LIVE_SEND_ENABLED=true`, `QUEUE_MODE=sqs`, `META_API_VERSION`, `META_BM_TOKENS={"yatta":"...","...":"..."}`, `META_APP_SECRETS=...`, `META_VERIFY_TOKEN`, `APP_API_KEY` (≥ 32). Depois cadastrar cada BM (`PUT /v1/meta/accounts/{bmKey}` com `dailyLimit` 4000 ou o tier liberado) e cada número (`PUT /v1/meta/senders/{id}`).

**Eva (secrets)**: `MESSAGING_MILLION_URL` (https), `MESSAGING_MILLION_API_KEY` (= `APP_API_KEY` do MM), `WHATSAPP_CLOUD_APP_SECRETS` (se houver mais de um app). O webhook da Meta de cada app aponta para `whatsapp-cloud-webhook` da Eva.

**Eva (dados)**: número oficial com finalidade "Disparo de campanha" e BM informada; templates sincronizados; flag `eva.disparo_oficial` e `eva.whatsapp_cloud` ligadas para a empresa; na campanha, "Canal de envio" = WhatsApp oficial.

## Verificação feita

| Checagem | Resultado |
| --- | --- |
| Java: `mvn test` completo (Windows, JDK 21, Postgres embarcado) | 325 testes; os do escopo Meta passam. Em rodadas concorrentes com outras cargas na máquina, testes de concorrência de orçamento de piloto (`PilotBudgetIntegrationTest`, `PilotIntegrationTest`, `RcsPilotIntegrationTest`) e o `ApplicationIntegrationTest` estouraram tempo; rodados sozinhos, passaram. No `main` limpo, rodados sozinhos, `ApplicationIntegrationTest` e `PilotBudgetIntegrationTest` também passam. |
| Java: `SenderRoutingIntegrationTest` (novo) | 5/5: teto por BM, roteamento por número/token, adiamento sem gastar tentativa, número pausado, token ausente, conflito de remetente |
| Eva: vitest (novos + `whatsapp-meta-cloud.test.ts`) | 45/45 |
| Eva: `deno check` das 3 Edges alteradas | ok |
| Eva: `tsc --noEmit` | ok no código novo; 1 erro pré-existente sem relação (`ReportsPage.tsx` importa `components/reports/ReportPresetControls`, ausente nesta cópia) |
| Eva: `padrao-eva-check`, prettier, eslint nos arquivos alterados | ok (os avisos de `any` são de linhas antigas do processador) |

Não testado: envio real à Meta, SQS real, a migration da Eva num Postgres com o schema de produção (ela faz patch por regex em 3 RPCs existentes e falha alto se o texto não bater), pgTAP e o e2e da tela.

## Pendências antes de produção

1. **Revisão humana** (áreas sensíveis do AGENTS.md da Eva): RPCs `SECURITY DEFINER` e isolamento por empresa; a revogação da regra do dono de 26/10.
2. **Trem da Eva**: a Eva exige escopo de trem (`docs/eden/specs/eva-trem-*.json`) e PR no repositório oficial `YattaTecnologiaTI/eva-disparador` para migration e Edge. Esta branch está no `messaging-million`, a pedido; levar a pasta `eva-disparador-RBD` para um trem é um passo à parte.
3. **Migration**: aplicar primeiro numa base de homologação com o schema de produção (as RPCs patchadas por regex podem ter divergido) e depois em produção, pelo fluxo da Eva (nunca `db push`).
4. **Homologação do MM**: subir com SQS e `META_BM_TOKENS`, cadastrar 1 BM e 1 número com `dailyLimit` baixo, mandar para números internos e conferir webhook, status na Eva e custo.
5. **Rampa**: começar com `dailyLimit` 4000 somado entre as BMs e `messagesPerSecond` 10 por número; subir conforme o tier e a qualidade (GREEN) de cada número.
6. **Custo**: marketing no Brasil ≈ US$ 0,0625 por mensagem na tabela da Meta (estimativa, já usada na Eva). 4 mil/dia ≈ US$ 250/dia.
7. `docs/ESTADO-ATUAL.md` da Eva será atualizado quando houver deploy ou flag ligada (nada mudou em produção).
