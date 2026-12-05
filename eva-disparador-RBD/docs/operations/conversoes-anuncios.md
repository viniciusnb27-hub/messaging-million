# Conversões para Meta e Google Ads (server-side)

A Eva devolve às plataformas de anúncio as vendas reais, para o algoritmo otimizar por venda e não só por clique. Tudo nasce **desligado**. Nada é enviado até o dono criar os segredos e ligar as flags.

## O que sai e quando

| Marco Eva            | Meta (evento)          | Google Ads (conversão offline) | Evento do `eva_event_ledger`                                     |
| -------------------- | ---------------------- | ------------------------------ | ---------------------------------------------------------------- |
| Lead entrou          | `Lead`                 | ação "Lead"                    | `lead.created`                                                   |
| Cadastro no portal   | `CompleteRegistration` | ação "Cadastro"                | `clinic.patient.onboarding.registered`, `registration.completed` |
| Degustação ativada   | `StartTrial`           | ação "Degustação"              | `trial.started`, `patient.clinic.trial.207.receipt`              |
| PIX pago (com valor) | `Purchase` (BRL)       | ação "Compra" (valor)          | `payment.received`, `finance.asaas_payment.received`             |
| Virou Cliente ativo  | `Subscribe`            | ação "Cliente ativo"           | `status.changed` com `status_after = PAGANTE` (uma vez por lead) |

O mapa evento → marco fica em `private.eva_ads_conversion_event_map` (coluna `enabled`). O mesmo PIX chegando por dois eventos gera um envio só.

## Dados enviados (LGPD)

- Só **hash SHA-256**: telefone (E.164, só dígitos) e e-mail (minúsculo, sem espaço), calculados dentro do banco. O worker nunca vê telefone ou e-mail em claro. A fila não guarda dado pessoal.
- Identificadores de clique gravados no lead: `fbclid`/`fbc`/`fbp`, `gclid`/`gbraid`/`wbraid`, UTMs.
- **Sem consentimento LGPD para anúncios registrado, nada sai.** O consentimento (versão do texto + data) é gravado pela captação em `eva_ads_lead_attribution_record(empresa, lead, sinais, {"granted":true,"version":"..."})`. `{"granted":false}` revoga e cancela os envios pendentes do lead.
- Lead sem consentimento fica esperando até 24 h (a captação pode gravar logo depois) e depois é descartado como `consent_missing`.
- Google só envia com clique (`gclid`, `gbraid` ou `wbraid`); Meta só com `fbclid`/`fbc` ou telefone/e-mail com hash.
- A política de privacidade e o texto de consentimento da captação/landing precisam citar o uso para anúncios. **Pedir revisão humana (LGPD)** antes de ligar.

## Segredos a criar (só nomes; o dono cria os valores)

Edge Function `eva-ads-conversions-worker` (Supabase → Edge Functions → Secrets). Cada destino só roda se **todos** os seus valores existirem.

Meta Conversions API:

- `META_CAPI_PIXEL_ID` — ID do pixel/dataset (Events Manager → Fontes de dados → configurações).
- `META_CAPI_ACCESS_TOKEN` — token de acesso da Conversions API (gerado nas configurações do dataset).
- `META_CAPI_API_VERSION` — opcional (padrão `v21.0`).
- `META_CAPI_TEST_EVENT_CODE` — opcional; enquanto existir, os eventos vão só para a aba "Testar eventos". **Remover para ir a produção.**

Google Ads:

- `GOOGLE_ADS_DEVELOPER_TOKEN`, `GOOGLE_ADS_CLIENT_ID`, `GOOGLE_ADS_CLIENT_SECRET`, `GOOGLE_ADS_REFRESH_TOKEN` — API do Google Ads (OAuth).
- `GOOGLE_ADS_CUSTOMER_ID` — conta de anúncios (10 dígitos, com ou sem hífen).
- `GOOGLE_ADS_LOGIN_CUSTOMER_ID` — opcional, conta gerente (MCC).
- `GOOGLE_ADS_CONVERSION_ACTION_LEAD`, `_REGISTRATION`, `_TRIAL`, `_PURCHASE` — ID de cada ação de conversão (tipo "Importação → Cliques"). Marco sem ID é ignorado.
- `GOOGLE_ADS_CONVERSION_ACTION_ACTIVE` — ação "Cliente ativo" (mesmo tipo). Marco sem ID é ignorado.
- `GOOGLE_ADS_API_VERSION` — opcional (padrão `v21`).

Agendador (`scheduler.env` da VPS, ver `como-ligar-funcoes-desligadas.md`):

- `EVA_ADS_CONVERSIONS_WORKER_ENABLED=true` (padrão desligado) e opcional `EVA_ADS_CONVERSIONS_WORKER_INTERVAL_MS` (mínimo e padrão 60 s / 5 min).

## Ordem para ligar

1. Publicar o trem `eva_trem_conversoes_20261026` (nada muda sem flag).
2. Criar os segredos do Meta, **com** `META_CAPI_TEST_EVENT_CODE`.
3. Ligar a flag `eva.ads_conversions` só para a MobiMedical: `insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('8669ed16-61bf-41e1-a95a-35d27ea2972e','eva.ads_conversions',true)` (registrar em `eva_feature_flag_audit`).
4. Ligar `EVA_ADS_CONVERSIONS_WORKER_ENABLED=true` no agendador.
5. Validar no Events Manager (abaixo). Depois remover `META_CAPI_TEST_EVENT_CODE`.
6. Repetir para o Google (conferir em Metas → Conversões → Diagnóstico; a conversão aparece em até 24 h).

Desligar: `update private.eva_feature_flag_overrides set enabled=false where flag_key='eva.ads_conversions'` (imediato; pedidos esperam) e/ou `EVA_ADS_CONVERSIONS_WORKER_ENABLED=false`.

## Como validar

Meta (Events Manager → seu dataset):

- Aba **Testar eventos**: informar o mesmo código de `META_CAPI_TEST_EVENT_CODE`. Cada marco deve aparecer como "Servidor", com `event_id` no formato `lead:lead:<uuid>` ou `purchase:payment:<ref>`.
- Aba **Visão geral → Qualidade da correspondência do evento**: telefone e e-mail com hash devem ser reconhecidos; `fbc` presente quando houve clique.
- **Deduplicação**: se o pixel do site também dispara `Lead`, use o mesmo `event_id` no pixel. Sem isso, a Meta conta duas vezes.
- `Purchase` precisa de `value` e `currency` (BRL): conferir R$ 39,90 para o plano individual.

Google Ads: Metas → Conversões → Resumo → ação de importação; status "Registrando conversões" e linha em Diagnóstico sem erro. O `orderId` evita duplicar.

Na Eva (sem expor dado pessoal):

- Tela/RPC `eva_ads_conversion_summary(empresa, de, até)`: contagem por marco, destino e estado.
- Códigos de falha em `private.eva_ads_conversion_jobs.last_code`: `consent_missing`, `consent_revoked`, `google_click_id_missing`, `meta_identifier_missing`, `meta_http_<n>`, `google_http_<n>`, `google_oauth_failed`.
- Retry: 8 tentativas com espera de 1 min até 6 h (429 e 5xx tentam de novo; outro 4xx falha direto, pois repetir não corrige).

## Quem conta como venda

`Purchase` só sai de dinheiro real de cliente **PAGANTE**: valor maior que zero. Pagamento marcado como cortesia (`billingMode=COURTESY`) ou de cliente em CORTESIA, DEGUSTACAO, DEPENDENTE ou CANCELADO (`clientStatus`) nunca é enviado. Cortesia e degustação não geram `Purchase`; a degustação gera só `StartTrial`. Quando `payment.received` passar a trazer o status vindo de `eva_client_status`, o filtro já o respeita.

## De onde vêm os cliques e o consentimento

- `fbclid`, `gclid` e UTMs vêm do último toque da captação (`public.crm_lead_acquisition_touches`); `fbc`, `fbp`, `gbraid`, `wbraid` e o consentimento de anúncios vêm de `eva_ads_lead_attribution_record`.
- O consentimento do formulário da captação é para **contato** (WhatsApp). Para usar o dado em anúncios é preciso um aceite próprio (texto + versão). Enquanto a landing/captação não chamar `eva_ads_lead_attribution_record` com `{"granted":true,"version":"..."}`, nada é enviado. Decisão do dono/jurídico: se o texto do formulário passar a cobrir anúncios, a captação só precisa chamar essa RPC no envio do formulário.

## Lead do Instagram/Facebook (meta-social-webhook)

Flag `eva.meta_social_inbound` (desligada; sem ela o webhook responde 404). Edge Function `meta-social-webhook`, URL `/functions/v1/meta-social-webhook` no app do Meta (objetos `page`, `instagram`; campos `leadgen` e `messages`).

Segredos da Edge Function: `META_SOCIAL_VERIFY_TOKEN`, `META_SOCIAL_APP_SECRET` (ou `META_APP_SECRET`), `META_PAGE_ACCESS_TOKEN`, `META_SOCIAL_INBOUND_KEY_ID` e `META_SOCIAL_INBOUND_KEY_SECRET` (chave do crm-inbound-lead da empresa).

Fonte: pôr o id da página do Facebook e o id da conta Instagram Business em `meta_page_ids` da fonte de captação da empresa. Lead Ads entram com origem instagram ou facebook (campo `platform` do Graph); mensagem direta só vira lead quando a pessoa escreve telefone ou e-mail (origem `instagram_dm` ou `facebook_dm`). Esses leads não têm aceite de anúncios: não geram conversão enquanto o aceite não for registrado.
