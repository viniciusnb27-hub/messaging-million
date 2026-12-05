---
titulo: Chaves e estado dos trens (47 a 54)
resumo: Quais chaves existem desde o Trem 47, em que estado cada uma nasceu e o que o ESTADO-ATUAL registra como ligado ou desligado em produção.
icone: checklist
---

# Chaves e estado dos trens (47 a 54)

Este capítulo é uma **fotografia datada**. A fonte do estado é o `docs/ESTADO-ATUAL.md` (arquivo vivo da equipe) e a do valor de nascimento é a migration que criou cada chave. O que está **ligado de verdade** em produção só o banco diz: confira antes de agir.

> [!ATENCAO]
> **Publicar não é ligar.** Toda chave nova nasce **desligada** (`false` na migration). Ligar é por empresa, com motivo registrado (`eva_admin_set_feature_flag`), com pedido do dono no chat, por trem e por ação. O padrão global fica em `private.eva_feature_flag_defaults`.

## Disparos e envios: pausados

- **Fila de disparos pausada:** `eva_whatsapp_global_dispatch_policy.enabled=false`. Nenhum envio proativo (lead novo) sai até o dono reativar.
- A faixa transacional do WhatsApp (avisos do paciente, cobrança já combinada) está em **modo de teste** desde o Trem 47.
- Por baixo, o agendador tem `OUTBOUND_MESSAGES_ENABLED`. **O deploy regrava esse valor como `false`**: reconferir depois de cada trem.
- Fora do ar também: e-mail de saída, Paglog, NFS-e e Google Ads.

## Ligadas em produção (segundo o ESTADO-ATUAL)

| Chave                          | O que faz                                                      | Onde / quando                                                  |
| ------------------------------ | -------------------------------------------------------------- | -------------------------------------------------------------- |
| Blocos 1, 2a, 3 e 4 do Trem 47 | Rodada final do MVP (cobrança/Asaas, clínica, funil, franquia) | Só MobiMedical, ligadas após o deploy de 29/10                 |
| `eva.venda_autonoma_mei`       | Venda sozinha pela IA, vendedor MEI                            | Ligada em 30/10 na MobiMedical                                 |
| `eva.meta_ads`                 | Captação por Meta Ads (conta Meta `1138677705787111`)          | Ligada em 30/10 na MobiMedical; fonte `mobimedical-site` ativa |
| `ACADEMY_SSO_ENABLED`          | Entrada única na Academy                                       | Ligada com OK do dono (Trem 49)                                |
| `eva.billing_dunning`          | Régua de cobrança                                              | **Ligada** (medido em produção em 06/11)                       |
| `eva.cobranca_regras_dono`     | Regras de cobrança escolhidas pelo dono                        | **Ligada** (medido em produção em 06/11)                       |
| `eva.asaas_assinatura_orfa`    | Assinatura Asaas sem correspondente na EVA                     | **Ligada** (desde 29/10, Trem 47; conferida em 06/11)          |

> [!ATENCAO]
> **A régua está ligada, mas falha ao enviar.** A faixa transacional do WhatsApp está em `test_mode` e recusa todo destino fora da lista de teste (`destination_not_in_test_list`). Hoje nenhum aviso de cobrança chega ao cliente. Tirar o `test_mode` é decisão do dono.

## Autorizadas pelo dono em 29/10, para ligar após o deploy dos Trens 50 e 51 (não vale para outros trens)

Na MobiMedical, depois de conferir `/readyz`. O ESTADO-ATUAL não registra se já foram ligadas: **conferir no banco**.

| Chave                                       | O que faz                                              |
| ------------------------------------------- | ------------------------------------------------------ |
| `eva.proposta_profissional`                 | Proposta comercial no formato profissional             |
| `eva.proposta_familiar_vidas`               | Proposta do plano Familiar por número de vidas         |
| `eva.franquia_supervisor_cadastra_vendedor` | Supervisor da franquia cadastra vendedor               |
| `eva.portal_planos_pos_degustacao`          | Portal mostra os planos ao fim da degustação           |
| `eva.flow_teste_numero`                     | Teste do Flow do CRM (envia só para destinos de teste) |

## Desligadas, esperando decisão ou teste

| Chave                                                   | O que faz                                                                        | Espera                                                                                   |
| ------------------------------------------------------- | -------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `eva.cobertura_paga_encadeada`                          | Cobertura paga em cadeia                                                         | Teste de pagamento                                                                       |
| `eva.finance_overdue_marking`                           | Marcar atraso                                                                    | Teste de pagamento                                                                       |
| `eva.cobranca_cancelamento_automatico`                  | Cancelar plano por atraso                                                        | Teste de pagamento                                                                       |
| `eva.clinic_paid_consultation`                          | Consulta paga na clínica                                                         | Teste de pagamento                                                                       |
| `eva.finance_offers_cleanup`                            | Limpeza de ofertas                                                               | O dono aprova a lista de ofertas                                                         |
| `eva.proposta_empresa_preco_faixa`                      | Preço de Empresa por faixa de vidas                                              | Repreçar o catálogo `COMPANY_*` (OK do dono)                                             |
| `eva.teto_contato_canais` (Trem 54)                     | Teto de contato entre canais e opt-out de e-mail                                 | Nasce em **modo sombra**; o dono olha antes de ligar                                     |
| `eva.origem_canal_disparo_email` (Trem 54)              | Origem e custo por canal de disparo e e-mail                                     | Dono                                                                                     |
| `eva.conversation_insights`                             | Análise de conversas (tela Qualidade das conversas, Trem 54)                     | Dono                                                                                     |
| `eva.ads_conversions_google`                            | Devolver conversões ao Google                                                    | Google desligado nesta fase                                                              |
| `eva.meta_social_inbound`                               | Mensagens sociais do Meta                                                        | Credenciais                                                                              |
| `eva.nfse_emission`                                     | NFS-e automática                                                                 | Token do emissor (`docs/operations/nfse-brasilnfe.md`)                                   |
| `eva.patient_erasure_auto`, `eva.patient_push_send`     | Exclusão automática e push do app                                                | Ver [App MobiMedical](app-mobimedical.md)                                                |
| `eva.asaas_conciliacao_separa_saas`                     | Tira as faturas SaaS (`gf-saas:`) da conciliação da EVA                          | Ligar **antes** de `eva.gestor_saas_billing`                                             |
| `eva.gestor_saas_conciliacao`                           | Dá baixa em fatura SaaS cujo webhook se perdeu                                   | Ligar junto com `eva.gestor_saas_billing`                                                |
| `eva.asaas_relatorio_divergencias`                      | Mostra chargeback, estorno parcial e checkout sem correlação no relatório diário | Só relatório, nenhuma baixa                                                              |
| `eva.asaas_chargeback_avulsa`                           | Chargeback de venda avulsa suspende o acesso; disputa ganha devolve sozinho      | Antes, conferir se o webhook da conta Yatta envia `PAYMENT_AWAITING_CHARGEBACK_REVERSAL` |
| `eva.asaas_baixa_dinheiro`                              | Baixa em dinheiro fica em conferência até a Diretoria confirmar                  | Ligar com `EVA_ASAAS_RECONCILIATION_CASH=true` no worker                                 |
| `eva.gestor_saas_billing`, `eva.gestor_asaas_org_setup` | Cobrança SaaS e Asaas por organização (GestorFlow)                               | Ver [GestorFlow](gestorflow-e-cruzeiro-life.md)                                          |

Travas que **não são chaves do banco** (variáveis do servidor ou das Edge Functions): `EVA_PATIENT_MOBILE_AUTH_ENABLED`, `EVA_INTEGRATION_SPEND_GATE_ENABLED` (pendente do dono nas Edges desde o Trem 47), `EVA_BILLING_DUNNING_*`, `EVA_ASAAS_RECONCILIATION_*`, `EVA_FOLLOWUP_ENGINE_ENABLED`, `GESTOR_*`. Nenhum workflow muda as das Edge Functions: quem tem acesso aplica à mão.

## Linha do tempo dos trens

| Trem                                                          | Data     | O que trouxe                                                                                                                                                                                                                                                                                                         | Estado em produção                                                                                                    |
| ------------------------------------------------------------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| 47 (`eva_trem_47_20261029`)                                   | 29/10    | Rodada final do MVP: 36 migrations, 15 frentes                                                                                                                                                                                                                                                                       | **No ar** (release `5217365a`)                                                                                        |
| 49                                                            | 29/10    | Correções de cobrança, paciente, cadastro pelo chat, alertas do C-level. Sem chave nova                                                                                                                                                                                                                              | **No ar** (release `31e748e9`, 7 migrations)                                                                          |
| 50 e 51 (`eva_trem_51_20261029`)                              | 29/10    | Num deploy só (decisão do dono): telas e regras da franquia, popup/fila e pós-degustação do portal, opt-out por produto, Blacklist, agentes, Flow em tela cheia, funil por papel (supervisor vê tudo; vendedor vê 5 colunas só dos leads dele), proposta profissional, Nova venda do vendedor, melhorias A–D do Flow | O escopo do Trem 52 registra "Trem 50+51 em produção" (base `da36182e`); o ESTADO-ATUAL não registra a data do deploy |
| 52 (`eva_trem_52_20261029`)                                   | 29/10    | Preço de Empresa do catálogo do portal atrás de chave desligada, limpeza de índices e FKs do banco, correções de segurança do convite e do documento da franquia                                                                                                                                                     | O ESTADO não registra o deploy; a chave de Empresa segue desligada                                                    |
| 53 (`eva_trem_53_20261030`)                                   | 30/10    | Meta: origem CTWA no chip, prontidão da captação, alertas e resumo diário, pgTAP da jornada do anúncio                                                                                                                                                                                                               | **No ar** desde 30/10 (release `659a4ff94`, 4 migrations)                                                             |
| 54 (`eva_trem_54_20261030`)                                   | 30/10    | Teto de contato, origem e custo por canal, tela Qualidade das conversas. Edges: `blast-processor`, `email-delivery-worker`, `followup-engine`, `resend-webhook`                                                                                                                                                      | Código na `main`; produção está em `b2f872f23` (deploy de 01/11), que o contém. Chaves **desligadas**                 |
| portal-rotas, cadastro-código, funil-site, WhatsApp flutuante | 30–31/10 | Rotas do portal, cadastro por código, eventos de funil do site, botão flutuante do WhatsApp                                                                                                                                                                                                                          | Na `main` até `b2f872f23` (em produção)                                                                               |
| e-mail, base de leads (Cofre)                                 | 03/11    | Consentimento de e-mail por empresa, vazão e aquecimento; ficha única de lead, supressão, Receita mensal                                                                                                                                                                                                             | Na `main`, **sem deploy**; vão no trem mobile                                                                         |
| mobile (`eva_trem_mobile_20261103`)                           | 03/11    | 7 migrations: e-mail, base de leads e app do paciente                                                                                                                                                                                                                                                                | Escopo registrado, **sem deploy**                                                                                     |
| GestorFlow (`eva_trem_gf_20261103`)                           | 03/11    | Multi-cliente (schema `gestor`), 4 migrations, 11 Edge Functions                                                                                                                                                                                                                                                     | Escopo em preparação, **sem deploy**                                                                                  |

> [!ATENCAO]
> **O arquivo de escopo de cada trem diz sempre "candidato, pendente de certificação"**, mesmo para trem já no ar. O estado real de cada trem está no ESTADO-ATUAL e na versão que `/readyz` devolve, não no JSON do escopo.

> [!PENDENTE]
> **Pendências do dono ligadas às chaves** (ESTADO-ATUAL): olhar o modo sombra do teto de contato antes de ligar as chaves do Trem 54; reativar os disparos quando quiser; o texto "o que está incluso" do plano; repreçar o catálogo de Empresa; secret `EVA_INTEGRATION_SPEND_GATE_ENABLED` nas Edges; tirar o modo de teste do WhatsApp transacional depois de conferir; decidir se o worker de conversões de anúncios fica ligado; prazo das etapas Perdido e Aguardando pagamento; os 15 duplicados da LSX; chip 3568, NFS-e e Paglog; revisar o PR #1009 (índices do banco).
