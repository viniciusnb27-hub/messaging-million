# Captação: leads de anúncio, site e landing page na Eva

Lead do Meta (Facebook/Instagram), do Google, do site ou da landing page entra no CRM com
canal, campanha e centro de custo. Com o consentimento LGPD, a conversa abre no chip da MobiMedical e a
frente Abordagem (#823) envia a abertura (A/B, oferta da degustação); a conversa segue no funil SPIN. Tudo começa desligado.

Migration `20261026230000_eva_captacao_leads_anuncios.sql`, Edges `lead-intake` e
`meta-leads-webhook`, trem `eva_trem_captacao_20261026`. Contrato de nomes para outras telas:
seção "Nomes" no fim.

## Endpoints

| Uso                    | URL                                                                                                  |
| ---------------------- | ---------------------------------------------------------------------------------------------------- |
| Formulário (POST)      | `https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/lead-intake?source=<fonte>`                   |
| Link de WhatsApp (GET) | `https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/lead-intake?source=<fonte>&wa=1&utm_source=…` |
| Webhook do Meta        | `https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/meta-leads-webhook`                           |

`<fonte>` é o `source_key` cadastrado em `private.eva_lead_intake_sources` (ex.: `mobimedical-site`).

### Campos aceitos no formulário (JSON ou form-urlencoded, até 16 KB)

| Campo                                                                 | Obrigatório | Observação                                                      |
| --------------------------------------------------------------------- | ----------- | --------------------------------------------------------------- |
| `name`                                                                | sim         | 2 a 120 caracteres                                              |
| `phone` (ou `whatsapp`)                                               | sim         | celular brasileiro, qualquer formato; vira `55DDD9XXXXXXXX`     |
| `email`                                                               | não         |                                                                 |
| `consent`, `consent_text`, `consent_at`                               | sim         | `true`, o texto exibido ao lado da caixa e a hora (ISO)         |
| `submission_id`                                                       | recomendado | um UUID por carregamento do formulário; reenvio vira repetição  |
| `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`, `utm_term` | não         | `utm_campaign` vira o centro de custo                           |
| `gclid`, `fbclid`, `page_url`, `referrer`, `product`                  | não         |                                                                 |
| `website`                                                             | —           | honeypot: tem de ir vazio; preenchido, responde 200 e não grava |

Respostas: `200 {ok:true}`; `422` `invalid_phone`/`invalid_name`/`invalid_email`/`consent_required`;
`429 rate_limited` (10 envios por IP em 10 min, 5 por telefone em 1 h); `403 origin_not_allowed`;
`404 source_unknown`; `503 intake_disabled` (flag desligada). Nenhum id volta para o navegador.

Canal: `ANUNCIO_GOOGLE` com `gclid` ou `utm_source=google` e mídia paga (`cpc`, `paid`…);
`ANUNCIO_META` com `utm_source` facebook/instagram e mídia paga, ou vindo do Lead Ads; `REDES`
para redes sem mídia paga; senão o canal padrão da fonte (`SITE` ou `LANDING`). Dono:
`EVA_INTERNO`, sem comissão.

### Snippet para o site

`docs/operations/captacao-formulario-site.html`: formulário mínimo com honeypot, consentimento,
UTM guardadas na sessão e o botão "Prefiro chamar no WhatsApp". Troque `FONTE` se usar outra.

Link de WhatsApp para botões, bio e anúncios de clique para WhatsApp (sem formulário):
`…/lead-intake?source=mobimedical-site&wa=1&utm_source=instagram&utm_medium=bio&utm_campaign=<nome>`.
A Edge grava um código `EVA-XXXXXX`, redireciona para `wa.me/<chip>` com o texto pronto e, quando
o cliente manda a mensagem com o código, a conversa fica ligada à origem. Com a flag desligada o
link ainda abre o WhatsApp, só não registra a origem.

## Meta Lead Ads (formulário nativo do anúncio)

1. Meta for Developers → app da empresa → Webhooks → objeto **Page** → campo **leadgen**.
2. URL de retorno: `…/functions/v1/meta-leads-webhook`; token de verificação = valor de
   `META_LEADS_VERIFY_TOKEN`. O Meta faz um GET e a Edge devolve o `hub.challenge`.
3. Assine a página da MobiMedical no app (`/{page-id}/subscribed_apps` com `leadgen`) e dê ao app a
   permissão `leads_retrieval` e `pages_manage_metadata`; gere um token de página de longa duração.
4. Cadastre o `page_id` em `meta_page_ids` da fonte (passo 3 de "Como ligar").
5. Teste no "Lead Ads Testing Tool" do Meta: o lead aparece no CRM com canal Anúncio Meta.

Cada POST tem a assinatura `X-Hub-Signature-256` conferida com `META_APP_SECRET` antes de qualquer
leitura; assinatura errada é 401. Os campos (`full_name`, `phone_number`, `email`; também
`first_name`/`last_name`, `telefone`, `whatsapp`) vêm do Graph API. Caixa de consentimento
personalizada desmarcada = lead sem consentimento: entra no CRM, mas a Eva não manda mensagem.
Falha temporária responde 500 e o Meta reenvia; a entrada é idempotente pelo `leadgen_id`.

## Segredos que o dono cria (Edge Function secrets; só os nomes)

| Nome                      | Para quê                                                |
| ------------------------- | ------------------------------------------------------- |
| `META_APP_SECRET`         | conferir a assinatura do webhook                        |
| `META_LEADS_VERIFY_TOKEN` | texto livre que você inventa e repete no painel do Meta |
| `META_PAGE_ACCESS_TOKEN`  | ler os campos do lead no Graph API                      |
| `META_GRAPH_API_VERSION`  | opcional (padrão `v23.0`)                               |

O formulário do site não precisa de segredo.

## Como ligar (depois do trem publicado)

1. Abordagem: a abertura é da frente Abordagem (`eva_ad_lead_opening_register`, PR #823). Antes de
   ligar, o #823 precisa estar publicado, a campanha do anúncio ligada em `eva_ad_lead_campaigns`
   (`campaign_key` = `utm_campaign` em minúsculas) e o motor de follow-up ligado. Sem a função, a
   captação só grava o lead (`first_touch_status = skipped_no_approach`) e não envia nada.
2. Fonte (SQL do dono, troque os valores entre `<>`):

   ```sql
   insert into private.eva_lead_intake_sources
     (source_key, empresa_id, default_channel, pipeline_id, allowed_origins, meta_page_ids,
      whatsapp_number, opening_agent_id, opening_device_id, active)
   values
     ('mobimedical-site', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'LANDING',
      '<funil do agente SPIN>', array['https://<landing>', 'https://<site>'], array['<page_id>'],
      '5541997264160', '<agente receptivo MobiMedical>', '<chip MobiMedical>', true);
   ```

3. Flags por empresa (canário = MobiMedical):

   ```sql
   insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
   values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.lead_capture_ads', true)
   on conflict (empresa_id, flag_key) do update set enabled = excluded.enabled, updated_at = now();
   ```

   Primeiro só `eva.lead_capture_ads` (lead entra, ninguém recebe mensagem). Conferido o CRM, ligue
   `eva.ad_lead_approach` do mesmo jeito.

4. O envio é da Abordagem e depende do que já existe: WhatsApp liberado
   (`eva_external_effect_controls`), motor de follow-up ligado (`eva_followup_settings.enabled` e as
   variáveis do scheduler; o deploy regrava `OUTBOUND_MESSAGES_ENABLED=false`, reconferir), chip
   conectado com `product_key` MOBIMEDICAL, limite diário do chip e horário comercial.
5. Desligar: `enabled = false` nas duas flags. Leads e toques já gravados ficam.

## Como testar

- Formulário: `curl -i -X POST '…/lead-intake?source=mobimedical-site' -H 'Origin: https://<landing>'
-H 'Content-Type: application/json' -d '{"name":"Teste","phone":"41999990000","consent":true,"consent_text":"Aceito","consent_at":"<agora ISO>","submission_id":"teste-1","utm_source":"instagram","utm_medium":"paid_social","utm_campaign":"teste"}'`
  → 200; repetir dá 200 sem novo lead; outro `Origin` dá 403; `"website":"x"` dá 200 sem gravar.
- Conferir: `select channel, utm_campaign, cost_center_key, first_touch_status, outcome from
public.crm_lead_acquisition_touches order by received_at desc limit 5;` e o card "Origem do
  lead" na aba Detalhes do lead (`/crm`).
- `first_touch_status`: `skipped_flag_off` (`eva.ad_lead_approach` desligada), `queued` (a Abordagem
  registrou a abertura, `first_touch_detail = PENDING`), `skipped_by_approach` (a Abordagem recusou:
  `first_touch_detail` traz FLAG_OFF, CAMPAIGN_OFF, SKIPPED_CLIENT, SKIPPED_CANCELLED,
  SKIPPED_OPTOUT…), `skipped_no_approach` (função da Abordagem ausente, fonte sem agente/chip ou
  erro ao abrir a conversa), `skipped_existing_conversation` (a Eva já conversa com o número),
  `skipped_opted_out`, `skipped_no_consent`, `skipped_duplicate`.
- Testes do repo: `tests/unit/lead-intake.test.ts` e pgTAP `eva_captacao_leads`.

## Riscos e limites (revisão humana: endpoint público, LGPD, WhatsApp)

- O consentimento do Lead Ads vem do próprio formulário do Meta (política de privacidade da
  MobiMedical). Recomendado incluir caixa personalizada "Aceito contato pelo WhatsApp".
- Se houver vendedor online no funil, o gatilho atual de distribuição atribui o lead a ele; o dono
  operacional continua `EVA`. Para a Eva sozinha, use um funil sem vendedores.
- A conversa nasce vazia no agente e no chip da fonte; a abertura (texto, A/B, oferta) é decidida e
  enviada pela Abordagem. Se ela recusar, a conversa fica aberta sem mensagem e a resposta do lead
  segue o caminho receptivo normal. Testar em homologação antes de ligar.

## Nomes (contrato para Aquisição, landing page, ROI e conversões)

- Tabela `public.crm_lead_acquisition_touches` (um toque por entrada; RLS de leitura do CRM).
- Leitura `public.eva_crm_lead_acquisition(p_empresa_id uuid, p_lead_ids uuid[] default null)`:
  primeiro toque por lead (canal, dono, comissão, centro de custo, UTM, campanha do Meta, datas,
  número de toques, consentimento).
- Evento `lead.created` em `eva_event_ledger` (`aggregate_type = 'client'`, `aggregate_id` = lead):
  empresa_id, client_id, actor/owner `EVA_INTERNO`, channel, source (= source_key), utm, campaign_id
  (campanha do Meta), touch_id. Sem nome, CPF ou telefone.
- `public.crm_lead_origins` (source = source*key, external_id = chave da entrada, attribution com
  channel, utm*\* e cost_center `<CANAL>/<utm_campaign>`): a frente Painéis lê para
  `eva_lead_attribution`.
- Guia para o marketing: `docs/operations/captacao-guia-marketing.md`.
- Flags `eva.lead_capture_ads`, `eva.ad_lead_approach`.

## Site e landing com Pixel (migration `20261027150000`)

Campos extras aceitos no formulário (todos opcionais): `fbp`, `fbc`, `gbraid`, `wbraid` (cookies e
ids de clique do navegador), `ads_consent` (`true` só se a pessoa marcou a caixa própria de
anúncios, separada do aceite de contato) e `ads_consent_version` (versão do texto exibido).
Depois de aceitar o lead, a Edge chama `eva_lead_intake_ads_signals` (melhor esforço: se falhar, o
lead já entrou). A função guarda os sinais que estão no formato certo, registra o aceite de
anúncios e troca o `event_id` do Lead pendente da Conversions API pelo `submission_id`, que o
Pixel do site usa como `eventID`: a Meta conta um Lead só. Sem aceite de anúncios nada sai para a
Meta nem para o Google (regra de `conversoes-anuncios.md`).

Leitura para a tela de Aquisição: `public.eva_acquisition_connections(p_empresa_id)` devolve um
array de seis itens `{key, state, secretsConfigured, lastLeadAt, lastError}` (mesmo formato de
`AcquisitionConnectionStatus`; `key` em `meta_lead_ads`, `meta_pixel`, `meta_capi`, `google_ads`,
`landing_page`, `site`; `state` em `connected`, `error`, `not_configured`, `unknown`).
`meta_pixel` fica conectado quando chegou um lead com `fbp` (o cookie só existe se o Pixel carregou).
