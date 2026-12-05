# Integrações externas

[← Índice](README.md) · Anterior: [Contatos e fornecedores](contatos-e-fornecedores.md)

Esta página lista **todo serviço de fora** com que a Eva conversa. Para cada um: o que faz, quem chama, onde fica a credencial (só o **nome**), o estado real em produção, risco e a decisão (**MANTER / DESLIGAR / REMOVER DEPOIS**). Foi escrita para TI, financeiro e diretoria operarem sem o dono.

Levantamento de 18/10/2026: código em `main` (`33d97ce7`), as 128 funções publicadas no Supabase, logs das últimas 24 h e contagem de linhas nas tabelas de cada integração. Nenhum segredo aparece aqui.

## Resumo

| Integração                         | Para que serve                                   | Estado em 18/10                                           | Decisão                                      |
| ---------------------------------- | ------------------------------------------------ | --------------------------------------------------------- | -------------------------------------------- |
| **Asaas**                          | Cobrança PIX e assinaturas dos planos            | Chave confirmada; webhook ativo; ativação final pendente  | MANTER (núcleo)                              |
| **UAZAPI**                         | WhatsApp da Eva e dos vendedores                 | Em uso (chip em produção, webhook recebendo)              | MANTER (núcleo)                              |
| **Salvy**                          | Compra e inventário de números para chips        | Pronta, desligada por flag; nenhum número comprado ainda  | MANTER (núcleo), desligada até o dono ligar  |
| **MobiMedical / LSX**              | Cadastro do paciente, agenda, pronto atendimento | Em uso no portal do paciente                              | MANTER (núcleo)                              |
| **Resend**                         | E-mail de campanha e relatórios                  | Pronta, envio desligado; nenhum e-mail enviado ainda      | MANTER (núcleo), desligada até o dono ligar  |
| **LLM (OpenAI + gateway Lovable)** | Respostas da Eva, extração de dados, relatórios  | Em uso (worker de mensagens rodando a cada minuto)        | MANTER (núcleo)                              |
| ElevenLabs                         | Transcrever áudio recebido no WhatsApp           | Worker roda, canário desligado                            | MANTER (atendimento)                         |
| Cofre (base de CNPJs)              | Consulta de empresa por CNPJ                     | Ativo pela tela de campanhas                              | MANTER. **Nunca apagar a base.**             |
| Portal Yatta (Central / SSO)       | Login único dos produtos Yatta                   | Ativo                                                     | MANTER (acesso)                              |
| Fruto (monitoramento)              | Painel externo lê a saúde da Eva                 | Ativo, protegido por chave                                | MANTER                                       |
| Evolution API                      | WhatsApp antigo                                  | 2 aparelhos, ambos desconectados desde julho; sem tráfego | DESLIGAR agora, REMOVER DEPOIS (dono decide) |
| Apify (Google Maps)                | Prospecção de leads por cidade                   | Sem chamada nas últimas 24 h                              | Dono decide (gasta crédito; ver riscos)      |
| MCP (ferramentas para agentes)     | Ferramentas só-leitura para agentes externos     | Liga sozinho se a variável não existir                    | DESLIGAR (`MCP_ENABLED=false`) até haver uso |
| Aiqfome                            | Coleta do catálogo público do aiqfome            | Desligada (423); tabelas vazias                           | Manter desligada; REMOVER DEPOIS             |
| ERP antigo (`erp-crm`)             | Enviar venda/oportunidade para o ERP             | Desligado (sem envio)                                     | Manter desligado; dono decide                |
| Notion                             | Base de conhecimento governada                   | OAuth bloqueado; nunca usado                              | REMOVER DEPOIS                               |
| Yatta Academy (SSO antigo)         | Abrir a Academy externa                          | Sem chamador; Academy agora é nativa                      | REMOVER DEPOIS                               |
| Cardápio / MobiPedidos             | Liberar o produto Cardápio                       | Só homologação; desligado                                 | Manter desligado (produto futuro)            |
| Lead Data Node                     | Base de leads privada                            | Desligado (503)                                           | Manter desligado                             |
| Aquecedor (Automind)               | Maturação de chip (Yatta Aquecimento, `/warmup`) | Desligado (`AUTOMIND_WARMUP_ENABLED`)                     | Ligar após as 2 confirmações com o Raul      |
| Carga RFB                          | Atualizar o Cofre com dados da Receita           | Não implantada                                            | Manter fora                                  |
| LLM privado (Ollama)               | Chat interno antigo                              | Aposentado em 01/10; rota ainda existe                    | REMOVER DEPOIS                               |
| Serasa                             | —                                                | **Não existe código.** Nada a fazer                       | —                                            |
| Google (OAuth/Sheets/Maps)         | —                                                | Não existe integração direta (Maps só via Apify)          | —                                            |

"DESLIGAR" quer dizer tirar a flag ou a variável no servidor. Não apaga dado nem função. Apagar código fica para um PR separado, depois de 30 dias sem uso.

## Como conferir se está funcionando

Tela **Administração → Integrações** (`/admin/integracoes`), só para a diretoria (EVA Flow):

- **Visão única**: Asaas, WhatsApp, Salvy, LSX e Resend, cada um com status **Verificado / Erro / Desligado / Não verificado** e com o horário do último evento recebido.
- **Verificar conexão** só pergunta ao provedor se a chave funciona. Não envia mensagem, não cobra, não compra número e não mexe em paciente. A chave nunca aparece na tela. Limite: 6 verificações por hora por provedor (Asaas: 3).
- **Erro** = o provedor recusou a chave ou está fora do ar. **Desligado** = a chave não está no servidor.

Os verificadores de UAZAPI, Salvy, LSX e Resend chegam com o PR #566 (função `integration-connection-check`). Até o deploy dele, só o Asaas tem botão.

## Núcleo da venda e do atendimento

### Asaas (cobrança)

- **O que faz:** cria a cobrança PIX/assinatura quando o cliente fecha um plano. O Asaas avisa o pagamento pelo webhook, e a Eva libera o plano e lança no financeiro.
- **Quem chama:**
  - Tela do vendedor (preparar venda) e portal do paciente (planos).
  - O agendador roda o `asaas-payment-inbox-worker` a cada 60 s.
  - Webhook de entrada: `asaas-webhook`.
- **Credencial:**
  - Chave de API no Cofre do Supabase (`eva_asaas_api_key`, lida pela função `eva_finance_asaas_runtime_secret`).
  - Mapeamento do webhook: `EVA_ASAAS_WEBHOOK_CONNECTIONS`.
  - Ambiente: `EVA_ASAAS_ENVIRONMENT`.
  - Liberações: `EVA_ASAAS_CHECKOUT_ENABLED`, `EVA_ASAAS_CHECKOUT_AUTHORIZATIONS`, `EVA_ASAAS_INBOX_WORKER_ENABLED`, `EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION`, `EVA_ASAAS_INBOX_WORKER_SECRET`.
  - Conciliação periódica (no mesmo worker): `EVA_ASAAS_RECONCILIATION_MODE` (`off` | `observe` | `repair`), `EVA_ASAAS_RECONCILIATION_ALERTS`, `EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES` (15), `EVA_ASAAS_RECONCILIATION_GRACE_MINUTES` (10). Lê do Asaas os pagamentos recebidos em 48 h e o estado do webhook (fila pausada); em `repair` põe na inbox o que o webhook não entregou. Relatório: `eva_finance_asaas_reconciliation_report(empresa, dia)`.
  - Vencida e cancelada na parcela (no mesmo worker): `EVA_ASAAS_INSTALLMENT_EVENTS_MODE` (`off` | `apply`). OVERDUE muda a parcela `pending` para `overdue`; DELETED não muda a parcela e abre alerta de revisão no financeiro.
  - Todas ficam desligadas se a variável não existir.
- **Segurança do webhook:** o cabeçalho `asaas-access-token` é comparado em tempo constante com o token do mapeamento, antes de ler o corpo. Token errado: 401, sem efeito. Evento repetido: idempotente pelo id.
- **Respostas do webhook:** só grava na inbox e responde; o worker processa depois.
  - 200: evento gravado, repetido, ignorado ou recusado de vez pelo banco. O recusado fica no log `asaas_webhook_event_rejected` e no painel de saúde.
  - 503: banco fora do ar (nada gravado). Tenta 2 vezes antes. O Asaas reenvia.
  - 401: token errado.
  - Depois de 15 falhas seguidas, o Asaas pausa a fila. O painel de saúde (EVA Flow) avisa: `asaas_webhook:paused` (pela conciliação), `asaas_webhook:5xx`, `asaas_webhook:auth` (3+ respostas 401 em 1 h) e `asaas_webhook:rejected`.
- **Estado em 18/10:**
  - Botão "Verificar conexão Asaas" ok (HTTP 200).
  - Webhook "EVA Recebimentos PIX" ativo, não interrompido, com os eventos CONFIRMED, RECEIVED, REFUNDED e RECEIVED_IN_CASH_UNDONE. **Faltam OVERDUE e DELETED.**
  - Nenhum pagamento recebido ainda (fila vazia).
  - O preflight da ativação falhou com `upstream_http_400`. Causa: permissão na rota somente-leitura do Supabase; correção no PR #556. O PR #559 adapta o preflight ao formato atual do Asaas (conta sem `id`, token do webhook oculto).
- **Eventos do webhook (conjunto final):**
  - Pagamento: PAYMENT_CONFIRMED, PAYMENT_RECEIVED.
  - Vencida (restringe o plano; marca a parcela `overdue`): PAYMENT_OVERDUE.
  - Cancelada (alerta de revisão; a parcela não muda): PAYMENT_DELETED.
  - Estorno (vai para revisão): PAYMENT_REFUNDED, PAYMENT_PARTIALLY_REFUNDED, PAYMENT_RECEIVED_IN_CASH_UNDONE.
  - Só se cartão for ligado: PAYMENT_CHARGEBACK_REQUESTED, PAYMENT_CHARGEBACK_DISPUTE, PAYMENT_AWAITING_CHARGEBACK_REVERSAL.
  - Qualquer outro evento é só registrado, sem efeito.
- **Custo:** tarifa por cobrança recebida (contrato Asaas).
- **Risco:** dinheiro. Toda mudança precisa de teste e da revisão do dono.
- **Dono:** financeiro + dono.
- **Runbook:** `docs/operations/eva-asaas-lsx-suspension-20261016.md`, `docs/releases/eva-patient-finance-activation-20261007.md`.

### UAZAPI (WhatsApp)

- **O que faz:** cria e conecta o chip, envia e recebe mensagens, recibos de leitura, áudio e código de acesso do paciente.
- **Quem chama:**
  - Telas: Dispositivos, Inbox, conversa do lead, pipeline de chips.
  - Agendador: respostas da Eva (`AGENT_REPLIES_ENABLED`), campanhas (`WHATSAPP_CAMPAIGNS_ENABLED`), follow-up e lembretes (`OUTBOUND_MESSAGES_ENABLED`), código do paciente (`EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_ENABLED`).
  - Webhook de entrada: `uazapi-webhook`.
- **Credencial:** `UAZAPI_URL` e `UAZAPI_ADMIN_TOKEN`. O token de cada chip fica no cofre de credenciais do banco.
- **Segurança do webhook:** token por aparelho, conferido contra o hash guardado. Token errado: 401.
- **Estado em 18/10:**
  - 7 aparelhos UAZAPI, 1 conectado.
  - Webhook recebeu eventos hoje.
  - 30 mensagens enviadas nos últimos 30 dias (última hoje, 21:46).
  - O worker de mensagens roda a cada minuto, sem erro relevante.
- **Custo:** mensalidade do servidor UAZAPI.
- **Risco:** canal de venda. Chip caído para a venda; o runbook do chip caído fica em [Operação diária](operacao-diaria.md).
- **Atenção:** o token do webhook UAZAPI vai na URL (o provedor não manda cabeçalho próprio). Proteger o log do proxy.

### Salvy (números)

- **O que faz:** compra número virtual, mantém o inventário e reconecta o chip quando cai.
- **Quem chama:**
  - Agendador: `salvy-inventory-sync` (a cada 15 min, `SALVY_INVENTORY_SYNC_ENABLED`) e `salvy-reconnect` (`SALVY_AUTOMATIC_RECONNECT_ENABLED`).
  - Webhook de entrada: `salvy-webhook`.
  - Compra só com aprovação da diretoria.
- **Credencial:** `SALVY_API_TOKEN`, `SALVY_WEBHOOK_SECRET`.
- **Liberações:** a compra exige `SALVY_PROVISIONING_ENABLED`, `EXTERNAL_EFFECTS` e `EVA_EXTERNAL_EFFECTS`, todos `true`, mais a liberação no banco e a aprovação da diretoria. Tudo desligado por padrão.
- **Segurança do webhook:** assinatura Svix (HMAC com o segredo), tolerância de 5 min, idempotência pelo `svix-id`. Teste novo: `tests/unit/salvy-webhook-signature.test.ts`.
- **Estado em 18/10:** tabelas da Salvy vazias. Nenhum número comprado, nenhum evento recebido.
- **Custo:** preço por número (contrato Salvy).
- **Risco:** compra é dinheiro, por isso fica desligada até o dono ligar.

### MobiMedical / LSX (clínica)

- **O que faz:** cria e atualiza o paciente na clínica; mostra agenda, especialidades e médicos; marca consulta; abre o pronto atendimento.
- **Quem chama:**
  - Portal do paciente (pelo servidor da Eva).
  - Tela da clínica (`/clinica`).
  - Cadastro de paciente pelo vendedor.
  - Webhook de entrada: `eva-clinic-provider-completion-webhook` (consulta concluída).
- **Credencial:**
  - `MEDICAL_API_TOKEN`.
  - O endereço vem do banco (`eva_clinic_product_config.base_url`) e só é aceito se for `https://portal.mobimedical.com.br` ou um endereço de `EVA_MOBIMEDICAL_ALLOWED_ORIGINS`.
  - Outras variáveis: `EVA_CLINIC_COMPLETION_WEBHOOK_SECRET`, `EVA_CLINIC_EMERGENCY_RETURN_URL`, `EVA_CLINIC_PATIENT_ORIGIN`.
- **Liberações (desligadas se a variável não existir):** `EVA_CLINIC_REAL_EFFECTS=1`, `EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED`, `EVA_CLINIC_FINANCIAL_SYNC_ENABLED` + `EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION`, `EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED`. `EVA_CLINIC_SUSPENSION_MODE` define se a Eva inativa o paciente na LSX (`provider_toggle`) ou manda para revisão manual.
- **Segurança do webhook:** HMAC sobre `timestamp.corpo`, com limite de relógio.
- **Estado em 18/10:**
  - Configuração MobiMedical ativa.
  - 3 vínculos de paciente.
  - 3 sessões de pronto atendimento.
  - Nenhum aviso de consulta concluída recebido ainda.
- **Risco:** clínica. Mudança só com teste.

### Resend (e-mail)

- **O que faz:** envia e-mail de campanha e relatório e recebe os avisos de entrega, devolução, abertura e clique.
- **Quem chama:**
  - Tela de campanhas de e-mail.
  - Agendador (`EMAIL_OUTBOUND_ENABLED`).
  - Webhook de entrada: `resend-webhook`.
  - Descadastro: `email-unsubscribe`.
- **Credencial:** `RESEND_API_KEY`, `RESEND_WEBHOOK_SECRET`. Teste de envio só para `EVA_EMAIL_TEST_RECIPIENTS`.
- **Segurança do webhook:** assinatura Svix (`svix-id`, `svix-timestamp`, `svix-signature`).
- **Estado em 18/10:** nenhum e-mail enviado nem evento recebido (tabelas vazias).
- **Atenção (ver Pendências):** os workers de e-mail exigem o cabeçalho de segredo interno, que o agendador não envia hoje. Ao ligar `EMAIL_OUTBOUND_ENABLED`, o envio pode falhar com 401.

### LLM (OpenAI + gateway Lovable)

- **O que faz:** respostas da Eva no WhatsApp, extração de dados do lead, relatórios, variações de campanha, simulador e Éden.
- **Quem chama:**
  - O worker de mensagens a cada minuto.
  - Telas: relatórios, simulador, Éden, assistente de campanha.
  - Simulador público, com limite por minuto.
- **Credencial:** `OPENAI_API_KEY`, `LOVABLE_API_KEY` (Gemini pelo gateway Lovable). Também há a credencial por agente, guardada no banco.
- **Verificação:** tela Agentes → "Saúde do LLM" (`eva-agent-llm-health`, só diretoria).
- **Custo:** por uso (tokens). É o custo variável que mais cresce com o volume.
- **Risco:** o simulador público gasta crédito com um link de compartilhamento e limite de 12 a 30 chamadas por minuto. Se houver abuso, desligar o link.

## Outras integrações

- **Meta Ads (Facebook e Instagram):**
  - Lê as campanhas e junta com as vendas. A Diretoria pausa, ativa e muda o orçamento, dentro de um limite.
  - Credencial: `META_ADS_ACCESS_TOKEN` (System User). Opcionais: `META_ADS_APP_SECRET` e `META_GRAPH_VERSION`.
  - Liberação: flag `eva.meta_ads` (desligada). Leitura diária: `EVA_META_ADS_SYNC_ENABLED`.
  - Passo a passo: [meta-ads.md](meta-ads.md).
- **ElevenLabs (voz):**
  - Transcreve o áudio recebido e responde em voz, por empresa: todo chip UAZAPI ligado à empresa no CRM, sem lista de chips.
  - Credencial: `ELEVENLABS_API_KEY`.
  - Liberação: flags `eva.voice_transcription` e `eva.voice_reply` por empresa (ligadas na MobiMedical) e `EVA_VOICE_UAZAPI_MEDIA_FETCH_ENABLED`.
  - Estado na tela de integrações (cartão Voz).
- **Cofre (CNPJ):**
  - `COFRE_CRM_API_BASE_URL` e `COFRE_CRM_API_TOKEN` (no servidor ou na configuração privada do banco).
  - A base (~450 mil CNPJs) fica fora da Eva e **nunca deve ser apagada**.
  - BrasilAPI é só referência secundária (`EVA_CNPJ_SECONDARY_MODE`, desligado).
- **Portal Yatta (Central/SSO):**
  - Rota `POST /auth/portal-session` do servidor da Eva.
  - Credencial: `YATTA_PORTAL_INTERNAL_URL`, `CENTRAL_API_KEY`, `CENTRAL_SSO_SERVICE_URL`.
  - A segurança desse login depende do Central.
- **Fruto:** `GET /internal/observability/v1/*` com `FRUTO_OBSERVABILITY_KEY` (comparação em tempo constante; sem chave, fica fechado).
- **Evolution API:**
  - Mesmas funções da UAZAPI (`evolution-webhook`, `evolution-list-instances`).
  - Credencial: `EVOLUTION_URL`, `EVOLUTION_API_KEY`.
  - Sem uso desde julho. Para desligar: remover as duas variáveis das Edge Functions. Não apagar `evolution-webhook`: se um aparelho antigo chamar, ele responde 401.
- **Apify:**
  - `APIFY_API_TOKEN`, tela Prospecção.
  - Liga sempre que o token existe.
  - Qualquer usuário ativo pode gastar crédito (limite de 8 buscas por minuto), e o token vai na URL do Apify.
  - Se mantiver: PR para exigir permissão e passar o token no cabeçalho.
- **MCP:**
  - Rota `/mcp` do servidor, ferramentas só-leitura (Éden, financeiro resumido, Academy, dados públicos).
  - No app, liga quando `MCP_ENABLED` **não** está definido. Em produção o deploy (`scripts/deploy-production-vps.sh`) lê o runtime.env e só liga com `MCP_ENABLED=true`; ausente ou outro valor = desligado (dono, 22/10).
  - Proposta: `MCP_ENABLED=false` no runtime.env até alguém usar.
- **Aiqfome:**
  - Coleta noturna do site público.
  - Liberações: `AIQFOME_CATALOG_SYNC_ENABLED` + `AIQFOME_CATALOG_SYNC_ACK` + segredo. Desligada.
  - Raspar site de terceiro é questão jurídica.
- **ERP antigo (`erp-crm`):**
  - `erp-crm-command`, `erp-crm-outbox-worker`, `erp-crm-webhook`.
  - Configuração por empresa no banco: `ERP_API_URL`, `ERP_CRM_API_KEY`, `ERP_TENANT_ID`, `ERP_CRM_WEBHOOK_SECRET`.
  - O worker só envia com o cabeçalho de liberação, que nenhum agendador manda. Na prática está desligado.
- **Notion:** `NOTION_OAUTH_*`. Só cria rascunho interno; nenhuma chamada ao Notion.
- **Academy SSO:** `academy-sso-handoff` sem chamador; o Yatta Academy atual não aceita o link que ela devolve. Ver [Academy](academy-integracao.md).
- **Cardápio/MobiPedidos:** `EVA_PRODUCT_CONTROL_PLANE_MODE=staging` + `EVA_CARDAPIO_DIGITAL_ENABLED`.
- **Lead Data Node:** `LEAD_DATA_*`, desligado.
- **Aquecedor (Automind):** `AUTOMIND_WARMUP_ENABLED` + `AUTOMIND_WARMUP_EMPRESA_ID` (Edge) e `AUTOMIND_WARMUP_ENABLED` (agendador, só a rodada de saída); credenciais `AUTOMIND_*`. O canário antigo (`AQUECEDOR_CANARY_*`) continua desligado. Passo a passo em `operacao-diaria.md` §8.
- **crm-inbound-lead:** entrada de lead assinada por HMAC com chave por empresa, para fontes externas.

## Funções publicadas que não estão no repositório

Há 128 funções em produção. Estas 19 não têm código no repositório e não passam pelo deploy:

`academy-sso`, `asaas-gateway`, `bridge-sync-user`, `chip-warmup-command`, `clinic-sso`, `cofre-campaign-state`, `cofre-overview`, `cofre-segments`, `cofre-settings`, `cofre-workspace`, `dev-portal-authorize`, `eva-voice-library-test-dispatch`, `evolution-live-status`, `mobi-outbound-readiness`, `salvy-area-codes`, `salvy-link-whatsapp-instance`, `salvy-provision-number`, `tenant-users`, `uazapi-live-status`.

Conferido em 18/10:

- `asaas-gateway` cria cobrança direto no Asaas, mas a permissão no banco (`eva_finance_can_operate_asaas`) devolve sempre `false`. Toda chamada recebe 403.
- `dev-portal-authorize` confere a sessão e o papel de diretoria (`c_level`) dentro do código.

Regra: **não apagar** função remota inesperada (pode ser chamada de fora). Remoção só por decisão do dono, depois de 30 dias sem chamada nos logs.

## Verificado em 18/10/2026

| Item                                                  | Resultado    | Como                                                                                                         |
| ----------------------------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------------ |
| Asaas: chave de produção                              | ok           | Botão da tela (HTTP 200)                                                                                     |
| Asaas: conta, dados comerciais, webhooks (só leitura) | ok           | Leitura pela VPS: 3 GETs com 200; webhook ativo e não interrompido                                           |
| Asaas: webhook com todos os eventos                   | **pendente** | Faltam PAYMENT_OVERDUE e PAYMENT_DELETED (dono inclui no painel)                                             |
| Asaas: preflight da ativação                          | **falhou**   | 400 por permissão no Supabase (PR #556); formato da conta e do token (PR #559)                               |
| Asaas: preflight do banco                             | ok           | `eva_mobimedical_finance_activation_preflight` sem bloqueios (catálogo 3/3, CNPJ, cobrança, clínica, worker) |
| Webhook Asaas: token errado = 401, idempotência       | ok           | Testes `asaas-webhook-auth`, `asaas-webhook-edge`, `asaas-webhook-handler`                                   |
| Webhook UAZAPI/Evolution: token por aparelho          | ok           | Testes `inboundWebhookContract`, `uazapi-receipt-contract`                                                   |
| Webhook Salvy: assinatura Svix, velho, ausente        | ok           | Teste novo `salvy-webhook-signature` (4 casos)                                                               |
| Webhook LSX: HMAC                                     | ok           | Testes `clinic-provider-completion-webhook-*`                                                                |
| Webhook Resend: Svix                                  | ok           | Teste `email-delivery-contract`                                                                              |
| Webhook ERP: HMAC                                     | ok           | Teste `crm-erp-integration-contract`                                                                         |
| Segurança das funções sem JWT                         | ok           | `edge-function-security-contract`, `edge-handler-auth-contract`; todas têm verificação própria               |
| Verificadores UAZAPI, Salvy, LSX, Resend              | **pendente** | Código e testes no PR #566; o teste ao vivo é depois do deploy, pelo botão                                   |
| Credencial exposta no repositório                     | nenhuma      | Varredura em `supabase/`, `src/`, `scripts/`, `deploy/`, workflows                                           |

Os testes de webhook e contrato que já existiam passaram em 18/10: 20 arquivos, 110 testes.

## Só o dono

1. **Asaas, webhook:** painel Asaas → Integrações → Webhooks → "EVA Recebimentos PIX" → marcar **PAYMENT_OVERDUE** e **PAYMENT_DELETED** → Salvar. Não trocar o token.
2. **Asaas, permissão do preflight:** aplicar o GRANT do PR #556 (pela sessão principal, ou colando as 4 linhas do arquivo `supabase/migrations/20261020013000_eva_finance_activation_readonly_authority.sql` no SQL Editor do Supabase).
3. **Asaas, conferir conta e webhook pela VPS** (Termius; só leitura, não imprime chave nem token): o comando está na nota da sessão. Ele mostra se o `accountRef` confere e se os eventos e o token estão certos.
4. **Asaas, ativar:** depois de 1 a 3 e do deploy do novo `main`, rodar `activate-patient-finance.yml` em `preflight` e, com o recibo `PREFLIGHT_PASSED`, em `activate`.
5. **Evolution:** decidir desligar. Se sim, remover `EVOLUTION_URL` e `EVOLUTION_API_KEY` dos secrets das Edge Functions (Supabase → Edge Functions → Secrets). Não apagar funções.
6. **MCP:** decidir. Se não usa, deixar `MCP_ENABLED=false` no `/opt/evadisparador/production/runtime.env` e recriar o runtime pelo workflow. Para conferir sem mostrar nada além da linha: `grep '^MCP_ENABLED=' /opt/evadisparador/production/runtime.env`.
7. **Apify:** decidir manter (e pedir o PR de permissão) ou remover `APIFY_API_TOKEN`.
8. **Salvy e Resend:** decidir quando ligar a compra de números e o envio de e-mail. Antes de ligar o e-mail, corrigir o cabeçalho do agendador (ver Pendências).
9. **`asaas-nominal-pix`:** a função cria um PIX real de R$ 5 para validar a conta. Só depende da diretoria e do modo live, não de uma flag. Decidir se fica.
10. **Funções só em produção:** decidir, depois de 30 dias sem chamada, quais das 19 acima remover.

## Pendências técnicas (PRs separados)

- O agendador (`scripts/eva-scheduler.mjs`) só manda `x-eva-internal-secret` para o worker do Asaas. `email-delivery-worker`, `report-delivery-worker`, `followup-cron`, `appointment-reminders-cron` e `data-retention-worker` exigem esse cabeçalho e vão responder 401 quando as flags forem ligadas. O caminho por systemd manda o cabeçalho.
- `device-create-instance` aceitava qualquer sessão sem operação. A correção está no PR #518 (operação obrigatória, limite de 10 por hora).
- Inventário: `asaas-webhook` aparece como `internal_secret` em `inventory.extensions.json`, mas usa token do provedor. Corrigir o rótulo.
- `eva-agent-llm-health` tem uma ação que faz um POST real na OpenAI. O inventário diz "só GET".
- Central (`scripts/central-auth-source/server.js`): o segredo de CSRF tem um valor fixo de reserva no código, e a comparação de chave não é em tempo constante. Corrigir no repositório do Central.
- Remoção de código (Aiqfome, Notion, Academy SSO, rota do LLM privado, Evolution): um PR por integração, depois da decisão.
- Schema `private`: o PostgREST de produção só expõe `public` (`.schema("private")` responde 406 PGRST106). As 14 Edge Functions que usavam esse caminho passaram a usar RPCs só do service role (migrations 20261020230000, 20261020230100 e 20261020230200), inclusive `asaas-nominal-pix` e `eva-voice-library-render`, que não têm chamador no app. O teste `edge-private-schema-guard` impede novos usos.
