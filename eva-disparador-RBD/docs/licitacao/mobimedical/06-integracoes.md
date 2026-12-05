# 6. Integrações

[← Índice](README.md) · Anterior: [Modelo de dados](05-modelo-de-dados.md) · Próximo: [Segurança](07-seguranca.md)

> **Resumo.** A MobiMedical conversa com três fornecedores: **Asaas** (PIX e assinatura), **LSX** (plataforma clínica
> e vídeo) e **WhatsApp** pela UAZAPI (código de acesso e avisos). Toda chamada de saída tem tempo limite, toda
> notificação de entrada é autenticada, e toda operação é **idempotente**: se o fornecedor repetir o aviso, ou a rede
> cair no meio, nada é cobrado ou ativado duas vezes. Cada integração pode ser desligada por uma chave sem parar o resto.

## 6.1 Padrões comuns

| Padrão                  | Como funciona                                                                                                                                 | Evidência                                                                     |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| Comando idempotente     | Toda ação externa nasce como comando com `idempotency_key` em `public.eva_commands`                                                           | `supabase/migrations/` (função `eva_command_*`)                               |
| Claim → efeito → finish | Reserva o efeito no banco, chama o fornecedor e registra o resultado; se não houve resposta clara, estado `UNKNOWN` e reconciliação posterior | `supabase/functions/eva-patient-plan-checkout`                                |
| Inbox de entrada        | Webhook grava o evento (único por conta + id) e responde rápido; um worker processa depois                                                    | `private.eva_finance_asaas_event_inbox`                                       |
| Outbox de saída         | Mensagem WhatsApp grava em `message_delivery_outbox` e um worker entrega; entrega incerta não é repetida                                      | `eva-patient-first-access-otp-worker/index.ts:124-129`                        |
| Flags de efeito         | Sem a variável, o efeito externo fica desligado                                                                                               | `docs/empresa/integracoes.md`                                                 |
| Logs sem dado pessoal   | Só códigos e status do fornecedor                                                                                                             | `eva-patient-plan-checkout/index.ts:112-133`; `_shared/mobmedical.ts:239-241` |

## 6.2 Asaas (pagamentos)

**Saída (EVA → Asaas)** — API REST v3. Base: `https://api.asaas.com/v3` (produção) ou `https://api-sandbox.asaas.com/v3`
(sandbox), escolhida por `EVA_ASAAS_ENVIRONMENT` (`supabase/functions/_shared/asaas-environment.ts:10-11`). Autenticação por
chave de API guardada no **Vault** do Supabase (`eva_asaas_api_key`), lida só pela função `eva_finance_asaas_runtime_secret`.

| Operação                       | Endpoint                           | Quando                           |
| ------------------------------ | ---------------------------------- | -------------------------------- |
| Buscar/criar cliente           | `GET/POST /customers`              | Checkout (CPF/nome do titular)   |
| Criar assinatura mensal        | `POST /subscriptions`              | Checkout                         |
| Listar cobranças da assinatura | `GET /subscriptions/{id}/payments` | Obter a 1ª cobrança              |
| QR Code PIX                    | `GET /payments/{id}/pixQrCode`     | Mostrar QR e copia-e-cola        |
| Cancelar assinatura            | `DELETE /subscriptions/{id}`       | Cancelamento (até 10 tentativas) |
| Reconciliar                    | busca por `externalReference`      | Estado `UNKNOWN`                 |

Implementação: `supabase/functions/_shared/finance-patient-subscription.ts:238-466`.

**Entrada (Asaas → EVA)** — Edge Function `asaas-webhook`.

| Item           | Contrato                                                                                                                                                                                         |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Autenticação   | Cabeçalho `asaas-access-token`, comparado (SHA-256, tempo constante) com o token da conta em `EVA_ASAAS_WEBHOOK_CONNECTIONS`, **antes** de ler o corpo (`_shared/asaas-webhook-auth.ts:155-182`) |
| Tamanho máximo | 256 KB                                                                                                                                                                                           |
| Resposta       | `200` gravado ou ignorado; `401` token inválido (sem efeito); `503` falha ao gravar (o Asaas reenvia)                                                                                            |
| Idempotência   | `unique(account_ref, event_id)` na inbox                                                                                                                                                         |
| Eventos        | ver [cap. 4.4](04-fluxos.md#44-pix--baixa--ativação-na-lsx)                                                                                                                                      |

**Falhas e tratamento**

| Falha                                      | Comportamento                                                                                                                                                   |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Asaas fora do ar no checkout               | Intent `UNKNOWN` ou `FAILED`; portal mostra "em verificação"; reconciliação por `externalReference`                                                             |
| Webhook não chega                          | Worker de inbox não tem o que processar; a equipe vê a parcela pendente; reconciliação manual pelo painel Asaas                                                 |
| Asaas pausa a fila após 15 falhas seguidas | Reativar no painel do Asaas depois de corrigir a causa (lição do incidente de 23/10/2026, ver [cap. 9](09-infraestrutura-e-operacao.md#97-incidentes-e-lições)) |
| Valor divergente                           | Pagamento não baixa a parcela; vai para revisão                                                                                                                 |
| Estorno                                    | Revisão humana; não reverte acesso automaticamente                                                                                                              |

## 6.3 LSX (plataforma clínica)

**Saída (EVA → LSX)** — API REST em `/api/clinic/`. Autenticação `Authorization: Bearer` com `MEDICAL_API_TOKEN`.
Endereço vem de `eva_clinic_product_config.base_url` e só é aceito se for `https://portal.mobimedical.com.br` ou origem em
`EVA_MOBIMEDICAL_ALLOWED_ORIGINS`. Redirecionamentos recusados (`redirect: "error"`), tempo limite de 12 s
(`supabase/functions/_shared/mobmedical.ts:74-123, 212-237`).

| Endpoint                                                 | Uso                                                        |
| -------------------------------------------------------- | ---------------------------------------------------------- |
| `create-patient`, `update-patient`, `filter-patients`    | Cadastrar/atualizar a vida                                 |
| `toggle-patient-status`                                  | Ativar / inativar                                          |
| `create-tag`, `update-tag`, `delete-tag`, `patient-tags` | Plano e estado financeiro (PAGANTE / ATRASADO / CANCELADO) |
| `create-emergency-consultation`                          | Abrir pronto atendimento (link de uso único)               |
| `consultation-history`                                   | Conferir consultas                                         |
| `scheduling`, `login-patient`                            | Agenda e acesso do paciente                                |

**Entrada (LSX → EVA)** — `eva-clinic-provider-completion-webhook`: HMAC com `EVA_CLINIC_COMPLETION_WEBHOOK_SECRET` sobre
`timestamp.corpo`, com tolerância de relógio; grava recibo com hash.

**Gates:** `EVA_CLINIC_REAL_EFFECTS=1`, `EVA_CLINIC_FINANCIAL_SYNC_ENABLED` + `EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION`,
`EVA_CLINIC_SUSPENSION_MODE` (`provider_toggle` | `manual_review`).

**Falhas e tratamento**

| Falha                                | Comportamento                                                                                              |
| ------------------------------------ | ---------------------------------------------------------------------------------------------------------- |
| LSX indisponível ao ativar           | Reconciliação com `attempts` e `next_attempt_at` (nova tentativa); a baixa do pagamento **não** é desfeita |
| LSX recusa suspender (403)           | Estado `UNKNOWN`, pendência em `eva_data_quality_issues` para revisão humana                               |
| Configuração inválida da LSX         | Não derruba a baixa do Asaas (sincronização isolada)                                                       |
| Link de sessão de domínio inesperado | Recusado (`assertApprovedProviderSessionUrl`)                                                              |

## 6.4 WhatsApp (UAZAPI)

**Saída** — `POST /send/text` da instância UAZAPI (`sendText`), com URL `UAZAPI_URL` e token da instância guardado em
`private.device_credentials` (lido só por service_role). Usos na MobiMedical: código OTP, aviso de aparelho novo e de troca
de PIN, link de vídeo após verificação de identidade, atendimento.

**Entrada** — `uazapi-webhook`: token por aparelho, conferido contra o hash guardado; rotação com sobreposição de 15 min;
token inválido → 401.

**Falhas e tratamento**

| Falha                            | Comportamento                                                                                       |
| -------------------------------- | --------------------------------------------------------------------------------------------------- |
| Chip desconectado                | Outbox fica `failed`; o paciente pode pedir reenvio (até o limite) ou usar outro canal com a equipe |
| Entrega incerta (timeout)        | `delivery_unknown`, **não** é reenviada automaticamente (evita dois códigos válidos)                |
| Bloqueio do número pelo WhatsApp | Rota de OTP pode ser trocada para outro chip ativo (`route_agent_id`)                               |

**Gates:** `EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_ENABLED`, `EVA_PATIENT_FIRST_ACCESS_OTP_DELIVERY_ENABLED`,
`EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED`, `AGENT_REPLIES_ENABLED`.

## 6.5 Verificação das integrações

Tela interna **Administração → Integrações** (`/admin/integracoes`): status por provedor (Verificado / Erro / Desligado /
Não verificado) e horário do último evento. "Verificar conexão" só consulta o provedor; não cobra, não envia mensagem e
não altera paciente.

## 6.6 Dependência de fornecedores (risco)

| Fornecedor      | Se parar                                         | Mitigação                                                                                               |
| --------------- | ------------------------------------------------ | ------------------------------------------------------------------------------------------------------- |
| Asaas           | Sem novos PIX; acessos já pagos continuam        | Fila de eventos; cobrança pode ser emitida depois; contratos e parcelas ficam na EVA                    |
| LSX             | Sem consulta por vídeo                           | Dependência crítica do serviço; SLA da LSX deve constar do contrato MobiMedical × LSX (**a confirmar**) |
| WhatsApp/UAZAPI | Sem OTP para novos cadastros e logins por código | Login por CPF + PIN continua funcionando; vários chips cadastráveis                                     |
| Supabase        | Indisponibilidade total                          | SLA e backups do provedor ([cap. 9](09-infraestrutura-e-operacao.md))                                   |
