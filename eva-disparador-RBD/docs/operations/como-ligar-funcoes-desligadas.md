# Como ligar as funções desligadas (roteiro de canário)

Fotografia de produção `cuzhggjtfamlhdvbzafj` em 25/10/2026, só leitura, código do `main` d9e8ff08 (trem 20, última migration `20261026510000`). Cada função: o que mudar, como conferir, como desligar, risco. Ligar uma por vez, na ordem da seção "Ordem" de `docs/ESTADO-ATUAL.md`. Nenhum passo aqui foi executado.

Empresa MobiMedical: `8669ed16-61bf-41e1-a95a-35d27ea2972e` (`$E` abaixo).

## 0. Mecânica comum

**Flag no banco** (as flags `eva.*` abaixo). O SQL editor roda sem JWT e a função recusa; setar o papel na mesma transação:

```sql
begin;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_admin_set_feature_flag('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.FLAG', true, null, null, null, 'motivo curto');
commit;
```

Desligar = mesma chamada com `false`. A mudança vale na hora e fica em `private.eva_feature_flag_audit`.

**Canário por `allowed_user_ids` não funciona nestas flags.** `private.eva_chips_flag` e `private.eva_patient_plan_flag` (usadas por chips, LLM, régua, cortesia) leem só `enabled`. O canário real é: (a) a empresa MobiMedical, que hoje tem 1 chip conectado, 1 contrato ativo e 3 conversas ativas nos últimos 10 dias; (b) os limites de cada função abaixo.

**Edge secrets** (Deno.env das funções): `supabase secrets set --project-ref cuzhggjtfamlhdvbzafj NOME=valor` ou painel Supabase → Edge Functions → Secrets. Valem nas próximas execuções. Não existe workflow para estes nomes; criar um exige pedido do dono (`AGENTS.md`).

**`scheduler.env` da VPS** (`/opt/evadisparador/production/scheduler.env`): só muda com `ssh eva-vps` e recriando o container do scheduler (ver o padrão de `.github/workflows/set-reactive-whatsapp-scheduler.yml`: trava de deploy, backup do arquivo, container candidato, rollback). Reiniciar não relê o arquivo. Conferir sem imprimir segredos: `grep -E '^(OUTBOUND_MESSAGES_ENABLED|EVA_FOLLOWUP_ENGINE_ENABLED|EVA_ASAAS_INBOX_WORKER_ENABLED)=' scheduler.env`. O deploy e a rotação de credencial regravam `OUTBOUND_MESSAGES_ENABLED=false`: reconferir depois de cada trem.

**Portão de WhatsApp** (`eva_external_effect_controls`, hoje `whatsapp` e `whatsapp_agent_reply` em `allowlist`, `global_allowed=false`). Vale para tudo que envia.

## 1. Follow-up e régua: bloqueio corrigido no código (migration 20261025240200)

Antes, `followup-engine` e a régua enviavam com `source: "followup"` (sem campanha) e a função de destino recusava todo envio (423 `whatsapp_destination_not_allowed`). Isso está corrigido: sem campanha, o destino só passa quando o **disparo global da empresa** está ligado pelo dono (controle `whatsapp` em `enabled`, com `global_allowed`). A allowlist por destino continua valendo só para campanha.

Consequência: para as seções 2 e 3 enviarem de verdade, o disparo global da MobiMedical precisa estar ligado pelo dono. Sem isso, o envio continua recusado (é o comportamento desejado: o portão de WhatsApp fica fechado).

## 2. Follow-ups (`followup-engine`)

1. **Mudar**
   - Banco (SQL como dono): `update private.eva_followup_settings set enabled=true, max_touches=1 where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e';` (padrão 6 toques, 09–19h SP, seg–sáb).
   - `scheduler.env`: `OUTBOUND_MESSAGES_ENABLED=true` e `EVA_FOLLOWUP_ENGINE_ENABLED=true`.
   - O `OUTBOUND_MESSAGES_ENABLED=true` também liga o `followup-cron` legado (pula empresas com motor novo ativo) e os lembretes de consulta. Hoje o legado também é barrado pelo portão acima.
2. **Conferir**
   - Exposição antes: conversas candidatas. Hoje ≤3 (`select count(*) from conversations where empresa_id=:E and status='active' and not agent_paused and archived_at is null and device_id is not null and last_message_at>now()-interval '10 days'`).
   - Depois: `select touch_kind, step_no, status, reason, created_at from private.eva_followup_touches order by created_at desc limit 20;` Esperado após o bloqueio da seção 1 ser corrigido: `SENT`. Antes: `FAILED / delivery_refused` e log `followup_engine_delivery_skipped` (status 423).
3. **Desligar**: `update private.eva_followup_settings set enabled=false where empresa_id=...` (imediato) e/ou `EVA_FOLLOWUP_ENGINE_ENABLED=false`.
4. **Risco e pré-requisitos**: cliente recebe mensagem automática (texto em `private.eva_followup_templates`, 4 tipos: lead sem resposta, proposta, cadastro, PIX abandonado). Pré-requisitos: chip01 conectado, opt-out/blacklist ativos (já aplicados no código), disparo global da empresa ligado pelo dono (seção 1), textos aprovados pelo dono.

## 3. Régua de cobrança e retenção

1. **Mudar**, em duas etapas
   - Etapa A (só planeja, sem enviar): flag `eva.billing_dunning` + Edge secret `EVA_BILLING_DUNNING_MODE=plan`.
   - Etapa B: `EVA_BILLING_DUNNING_MODE=send` e `EVA_BILLING_DUNNING_BATCH=1` (padrão 20).
   - Retenção: flag `eva.retention_offer`, depois, só depois de a régua estar estável.
   - O passo roda dentro do `asaas-payment-inbox-worker`, chamado pelo scheduler a cada 60 s: `scheduler.env` precisa de `EVA_ASAAS_INBOX_WORKER_ENABLED=true` (conferir; não consegui ler).
2. **Conferir**: `select step, status, skip_reason, error_code, scheduled_for from private.eva_billing_dunning_messages order by created_at desc limit 20;` Hoje há 1 contrato ativo (o do dono) e 0 parcelas na janela D-3..D+3, então o esperado é `planned: 0` até a próxima parcela dele entrar na janela. O recibo do worker traz `enabled`, `mode`, `planned`, `externalEffects:false`.
3. **Desligar**: `eva_admin_set_feature_flag(..., 'eva.billing_dunning', false, ...)` (o plano devolve `flag_off`) e `EVA_BILLING_DUNNING_MODE=off`.
4. **Risco**: texto de cobrança e desconto (D+3 5%, teto 10%, retenção 20% por 1 mês) pedem aprovação do dono. O aceite de retenção não aplica desconto no Asaas (fica `financeActionRequired`). Seção 1 vale aqui. Pré-requisitos: chip conectado, conciliação Asaas (seção 8) ligada em `observe` para a parcela estar atualizada.

## 4. Pool de chips (reserva 30%, troca de chip, OTP pelo chip)

Flags, nesta ordem: `eva.chips_pool`, depois `eva.chips_roteador` (troca de chip na resposta, OTP pelo chip da conversa #771, retomada de respostas presas #773 e grupo por produto #775 só valem com ela ligada). `eva.chips_conversa_cliente` e `eva.chips_agente_por_tipo` ficam de fora deste canário.

1. **Mudar**: só as duas flags, via seção 0. A reserva de 30% já está gravada em `private.eva_chip_pool_settings` (OTP 10%, resposta 20%, disparo 70%, limite 200 por chip); a flag `eva.chips_pool` é que passa a aplicá-la. Nenhum env.
2. **Conferir**
   - `select private.eva_chip_pool_capacity('0c500500-1ed1-40c9-9e60-093c338a6ef8');` Hoje (flag off): `limit 200`, `caps` otp 20 / blast 140 / replyMin 40, `used` 0, `stage ativo`. Com a flag ligada, o disparo passa a respeitar `remaining.blast`.
   - Troca de chip e OTP: `select * from private.eva_chip_router_job_revivals order by last_revived_at desc limit 10;` e um OTP de teste do dono (o log do envio mostra o chip usado).
3. **Desligar**: as duas flags em `false`; nada mais muda. Para voltar à cota padrão: `delete from private.eva_chip_pool_settings where empresa_id=:E`.
4. **Risco e pré-requisitos**: só 1 dos 9 chips está conectado (chip01 `0c500500…`): com um chip não há troca para testar. Reconectar os chips 02–04 (pendência do dono) antes de `eva.chips_roteador`. Dois chips da empresa estão sem `product_key` (`1ae111c2…`, `ac36cd00…`, desconectados): preencher antes do #775. O roteador de entrada usa `eva_chip_router_configure` (agente padrão) e hoje `private.eva_chip_router_settings` está vazia. Área sensível (OTP do portal e isolamento por empresa/produto): pedir revisão humana.

## 5. Economia de tokens

Sete flags por empresa (config padrão entre parênteses): `eva.llm_medicao`, `eva.llm_prompt_cache`, `eva.llm_respostas_curtas` (220 tokens), `eva.llm_juntar_mensagens` (4000 ms), `eva.llm_resposta_regra`, `eva.llm_memoria_resumida` (8 recentes, resumo a cada 10), `eva.llm_teto_tokens` (60000/conversa/dia). Ligar uma por vez, na ordem: medição (2–3 dias de linha de base) → prompt_cache + respostas_curtas → juntar_mensagens → resposta_regra → memoria_resumida → teto_tokens.

1. **Mudar**: só a flag, via seção 0. Sem env. As Edges `process-message` e `process-message-worker` já estão publicadas e funcionam sem a flag (comportamento antigo).
2. **Conferir**: `select * from private.eva_llm_cost_daily order by day desc limit 10;` e `select outcome, prompt_tokens, cached_prompt_tokens, estimated_cost_usd, latency_ms from public.ai_llm_usage order by occurred_at desc limit 10;` Esperado: uma linha por resposta, a partir da medição. `llm_teto_tokens`: alerta `llm_token_cap_exceeded` em `eva_data_quality_issues`.
3. **Desligar**: flag em `false` (volta ao antigo na hora).
4. **Risco**: `juntar_mensagens` atrasa a resposta em 4 s; `resposta_regra` responde "ok/obrigado" sem IA; `respostas_curtas` muda o tom; `memoria_resumida` grava resumo do cliente em `private.eva_conversation_memory` (LGPD) e faz chamada extra. Pré-requisito: chip01 conectado e o agente respondendo. Conferir a medição antes de ligar as demais.

## 6. Análise semanal (`eva-conversation-insights`)

Hoje não roda sozinha e não há dados para analisar.

1. **Mudar**
   - A Edge lê a flag `eva.conversation_insights` do **padrão global**, não da empresa (`eva_conversation_insights_enabled`). `eva_admin_set_feature_flag` grava só override por empresa e não ativa: usar `update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.conversation_insights';` (SQL como dono).
   - Dados: `public.conversation_outcomes` tem 0 linhas e nada agenda o sync. Rodar uma vez, como service_role (seção 0): `select public.eva_conversation_outcomes_sync(now() - interval '30 days', 500);`
   - Execução manual (nada agenda): POST em `/functions/v1/eva-conversation-insights` com `Authorization: Bearer <chave de serviço>` e `x-eva-internal-secret`, corpo `{"empresa_id":"<E>","days":7,"sample_size":10,"cost_cap_micro_usd":200000}`. Quem tem as chaves faz; não colar nem registrar.
2. **Conferir**: `select status, sampled_count, evaluated_count, cost_micro_usd, report from public.conversation_insight_runs order by created_at desc limit 3;` Esperado `completed` (ou `capped`) com custo ≤ o teto (padrão US$0,50, máximo US$2,00) e sugestões `pending` em `conversation_insight_suggestions`; nada é aplicado sozinho.
3. **Desligar**: `update private.eva_feature_flag_defaults set enabled=false where flag_key='eva.conversation_insights';`
4. **Risco**: manda trechos de conversas de clientes ao modelo `gpt-4o-mini` (LGPD; o prompt manda não citar dados pessoais). Precisa da chave do LLM da plataforma. Sem agendador, a "semanal" depende de alguém rodar ou de um PR com o agendamento. Pré-requisito: ter conversas ganhas e perdidas gravadas (hoje 0).

## 7. Cortesia de 30 dias

1. **Mudar**
   - Flag `eva.clinic_courtesy` (seção 0). **Verificado em 25/10: já está ligada na MobiMedical.** Ligada sozinha não concede nada. Os 32 pacientes importados da LSX ficam em CORTESIA só depois de o dono revisar um a um (ver `docs/empresa/status-do-cliente.md`). Desligar a flag corta a cortesia de todos, então não mexer sem decisão.
   - Canário de um paciente, como service_role: `select public.eva_clinic_courtesy_grant('<client_id do paciente de teste>', 30, 'canário do dono');`
   - Só depois, para conceder a todos os importados: Edge secret `EVA_CLINIC_LSX_IMPORT_COURTESY_ENABLED=true` (a importação já roda em `apply`; o próximo ciclo concede 30 dias a todos os pendentes). Não ligar este passo antes de validar o canário.
2. **Conferir**: `select status, starts_at, ends_at from private.eva_clinic_courtesies;` e `select action, status_before, status_after from private.eva_clinic_courtesy_ledger order by occurred_at desc limit 10;` No portal desse paciente: plano "Cortesia até DD/MM" e o pronto atendimento abre. Na lista de clientes (`/crm/clientes`) o status aparece.
3. **Desligar**: flag em `false` (toda cortesia deixa de dar acesso, estado `CANCELADO`) ou encerrar uma por `eva_clinic_courtesy_close`. Remover o secret `EVA_CLINIC_LSX_IMPORT_COURTESY_ENABLED` para não conceder novas.
4. **Risco**: acesso gratuito ao pronto atendimento (custo na LSX). Ao fim da cortesia, a conciliação com a LSX inativa o paciente lá (efeito externo). Quem já paga (o dono) nunca é alterado. Áreas sensíveis: portal e financeiro. Outra sessão está mexendo na cortesia: reler a migration `20261024270200` antes de executar.

## 8. Conciliação Asaas

1. **Mudar**: Edge secrets (todos no `asaas-payment-inbox-worker`; ausente = desligado, valor inválido = recusa rodar):
   - Passo 1: `EVA_ASAAS_RECONCILIATION_MODE=observe` (só lê o Asaas e guarda o relatório; não escreve no Asaas nem na inbox).
   - Passo 2, depois de dias limpos: `EVA_ASAAS_RECONCILIATION_MODE=repair` (põe na inbox o `PAYMENT_RECEIVED` de pagamento sem evento após a carência de 10 min; o worker dá a baixa como o webhook daria, sem baixa dupla).
   - Opcionais: `EVA_ASAAS_RECONCILIATION_ALERTS=true` (abre alertas em `eva_data_quality_issues`), `EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES` (padrão 15), `EVA_ASAAS_RECONCILIATION_GRACE_MINUTES` (padrão 10).
   - `scheduler.env`: `EVA_ASAAS_INBOX_WORKER_ENABLED=true` (conferir; chama o worker a cada 60 s).
2. **Conferir**: `select mode, status, started_at from private.eva_finance_asaas_reconciliation_runs order by started_at desc limit 5;` (hoje vazia) e, como service_role, `select public.eva_finance_asaas_reconciliation_report('8669ed16-61bf-41e1-a95a-35d27ea2972e', current_date);` Esperado: pago no Asaas = baixado na EVA; sem divergência. O recibo do worker traz `webhook: ok|interrupted|disabled`.
3. **Desligar**: `EVA_ASAAS_RECONCILIATION_MODE=off` (ou remover o secret).
4. **Risco e pré-requisitos**: antes, no painel Asaas, conferir que a fila do webhook "EVA Recebimentos PIX" não está pausada (pendência do dono). `repair` mexe em financeiro: pedir revisão humana. Lê até 50 páginas de 100 pagamentos por ciclo (limite de taxa do Asaas). Outra sessão está mexendo na conciliação: reler `20261024270100` antes de executar.

## 9. Dados completos dos pacientes importados da LSX

1. **Mudar** (depois do deploy da migration `20261026510000` e das Edge Functions)
   - Flag `eva.clinic_lsx_profile_import` ligada para a empresa (seção 0). A importação já precisa estar em `apply` com `eva.clinic_lsx_import`.
   - Reprocessar os já importados: workflow `configure-production-runtime`, campo `clinic_lsx_profile_backfill_key` com uma chave nova (ex.: `perfil-v1`). O próximo ciclo do worker relê a LSX inteira uma única vez para essa chave. Chave igual não roda duas vezes; para repetir, usar outra (`perfil-v2`).
2. **Conferir**: `select profile_counters from private.eva_clinic_lsx_import_runs where profile_backfill_key='perfil-v1';` e `select issue_code, count(*) from public.eva_data_quality_issues where issue_code like 'lsx_%' and status='OPEN' group by 1;`. A ficha 360 passa a trazer nascimento, sexo, endereço e plano.
3. **Desligar**: flag em `false` e remover o secret `EVA_CLINIC_LSX_IMPORT_PROFILE_BACKFILL_KEY`.
4. **Risco**: só dado. Preenche o que está vazio (a EVA nunca é sobrescrita), não cria conta de portal, PIN, cortesia nem mensagem, e não dá "aceite" de campanha. Telefone/e-mail de outro cliente, fixo, CPF divergente e dado inválido viram item de qualidade, sem gravar.

## 10. Nota fiscal pela BrasilNFe (NFS-e)

Estado: pronta e **desligada** (migration `20261026410000`; flag `eva.nfse_emission` nasce OFF e não tem override em produção).

1. **Mudar**
   - Secret da Edge `eva-nfse-worker`: `BRASILNFE_TOKEN`. O dono cola o token. Nunca no chat nem no repositório.
   - Secret da Edge `EVA_NFSE_WORKER_ENABLED=true`. **A Edge confere essa variável também**, então ela é obrigatória no Supabase, não só no agendador.
   - `scheduler.env`: `EVA_NFSE_WORKER_ENABLED=true` (liga o job `eva-nfse-worker`). Recriar o container pelo workflow da seção 0.
   - Dados da empresa em `public.eva_nfse_settings`: CNPJ, inscrição municipal, item da lista de serviço, CNAE, alíquota de ISS, regime tributário e a data de início (`emit_from`). Começar com `ambiente = HOMOLOGACAO`.
   - Flag `eva.nfse_emission` ligada para a empresa (seção 0), só depois de testar em homologação.
2. **Conferir**: `select status, numero, motivo from public.eva_nfse_invoices order by created_at desc limit 10;` (status PENDENTE, EMITIDA, ERRO ou CANCELADA). PDF e XML ficam em `public.eva_nfse_files`.
3. **Desligar**: flag em `false` e `EVA_NFSE_WORKER_ENABLED=false` (Edge e agendador).
4. **Risco**: emite nota fiscal oficial. Entra todo pagamento confirmado de cliente PAGANTE, inclusive de quem atrasou depois (a nota sai na entrada do dinheiro, decisão do dono de 26/10); nunca cortesia, degustação, dependente ou valor zero. Estorno cancela a nota. Ambiente de produção só depois do aceite do dono. O endereço da API BrasilNFe é fixo no código.

## 11. Meta Ads (Facebook e Instagram)

Estado: pronto e **desligado** (migration `20261026330000`; flag `eva.meta_ads` OFF).

1. **Mudar**
   - Secrets da Edge `eva-meta-ads`: `META_ADS_ACCESS_TOKEN` (System User do Business Manager) e `META_ADS_APP_SECRET` (usado no `appsecret_proof`). `META_GRAPH_VERSION` é opcional (padrão `v23.0`).
   - `scheduler.env`: `EVA_META_ADS_SYNC_ENABLED=true`. Job diário, intervalo em `EVA_META_ADS_SYNC_INTERVAL_MS` (padrão 24 h, mínimo 1 h).
   - Flag `eva.meta_ads` ligada para a empresa, com o limite de orçamento em `public.eva_meta_ads_settings` (padrão R$ 200,00 por dia).
2. **Conferir**: `select * from public.eva_meta_ads_insights_daily order by day desc limit 10;` e `public.eva_meta_ads_assets` (contas, páginas e Instagram que o token enxerga).
3. **Desligar**: flag em `false` e `EVA_META_ADS_SYNC_ENABLED=false`.
4. **Risco**: mexe em gasto real de anúncio. Pausar, ativar ou mudar orçamento só com pedido da Diretoria e confirmação de quem tem permissão (a tela pede as duas). Pedir o "sim" do dono.

## 12. Google Ads

Estado: lê e controla, mas **desligado**. Flags `eva.google_ads_sync` (leitura) e `eva.google_ads_controls` (pausar, ativar e orçamento), ambas OFF.

1. **Mudar**
   - Secrets da Edge `eva-google-ads-sync`: `GOOGLE_ADS_CLIENT_ID`, `GOOGLE_ADS_CLIENT_SECRET`, `GOOGLE_ADS_DEVELOPER_TOKEN`, `GOOGLE_ADS_REFRESH_TOKEN`, e `GOOGLE_ADS_LOGIN_CUSTOMER_ID` quando a conta é gerente. `GOOGLE_ADS_API_VERSION` é opcional.
   - Flags `eva.google_ads_sync` e, depois, `eva.google_ads_controls`, por empresa.
2. **Conferir**: `select * from public.eva_google_ads_campaign_daily order by day desc limit 10;`.
3. **Desligar**: as duas flags em `false`.
4. **Ponto em aberto (código)**: a Edge `eva-google-ads-sync` diz no comentário que é "só do agendador", mas **nenhum job do agendador a chama hoje**. Sem um PR de código, a leitura do Google Ads não roda sozinha. Isso não é uma ativação de flag: é trabalho de código.
5. **Risco**: mesmo de Meta Ads, gasto real. Pedir o "sim" do dono.

## 13. Conversões de volta para Meta e Google

Estado: pronto e **desligado** (migration `20261026320000`; flag `eva.ads_conversions` OFF).

1. **Mudar**
   - `scheduler.env`: `EVA_ADS_CONVERSIONS_WORKER_ENABLED=true` (roda a cada 5 min por padrão).
   - Meta (Conversions API): `META_CAPI_PIXEL_ID`, `META_CAPI_ACCESS_TOKEN`, `META_CAPI_API_VERSION` (padrão `v21.0`). `META_CAPI_TEST_EVENT_CODE` só para teste.
   - Google (conversão offline): `GOOGLE_ADS_CUSTOMER_ID`, os quatro `GOOGLE_ADS_CONVERSION_ACTION_*` (LEAD, REGISTRATION, TRIAL, PURCHASE) e as credenciais OAuth da seção 12.
   - Cada destino só envia se **todas** as variáveis dele estiverem certas. Falta uma, o destino fica parado.
   - Flag `eva.ads_conversions` ligada para a empresa.
2. **Conferir**: `select * from public.eva_ads_conversion_summary;` (contagem por marco, destino e estado).
3. **Desligar**: flag em `false` e `EVA_ADS_CONVERSIONS_WORKER_ENABLED=false`.
4. **Risco**: manda hash de dados do cliente para Meta e Google. Só vai com consentimento de anúncios registrado. Sem consentimento, o item fica SKIPPED e nada sai.

## 14. WhatsApp oficial (Meta Cloud API)

Estado: pronto e **desligado** (migration `20261026350000`; flag `eva.whatsapp_cloud` OFF). O disparo em massa continua na UAZAPI. O número oficial serve para atendimento, código de acesso e cobrança, nunca para disparo.

1. **Mudar**
   - Secrets das Edges `whatsapp-cloud-webhook` e `whatsapp-cloud-templates`: `WHATSAPP_CLOUD_ACCESS_TOKEN`, `WHATSAPP_CLOUD_VERIFY_TOKEN`, `WHATSAPP_CLOUD_APP_SECRET`. `WHATSAPP_CLOUD_GRAPH_VERSION` é opcional.
   - No painel da Meta, apontar o webhook para a função `whatsapp-cloud-webhook` com o verify token.
   - Cadastrar o número como dispositivo `meta_cloud`, com o Phone Number ID em `instance_name`. A Diretoria escolhe a finalidade (atendimento, código ou cobrança).
   - Sincronizar os templates pela função `whatsapp-cloud-templates`.
   - Flag `eva.whatsapp_cloud` ligada para a empresa.
2. **Conferir**: `private.eva_whatsapp_official_templates` (status de aprovação) e `public.eva_whatsapp_official_window` (janela de 24 h aberta ou fechada).
3. **Desligar**: flag em `false`. Com a flag desligada, o webhook só confirma o recebimento e não grava nada.
4. **Risco**: fora da janela de 24 h só sai template aprovado pela Meta. Cobrança por mensagem da Meta: o custo é estimado, conferir na tabela oficial.

## 15. Captação de leads e abordagem

Estado: no código, e **ligado na MobiMedical** (verificado em produção em 25/10/2026: `eva.lead_capture_ads` e `eva.ad_lead_approach` estão true na empresa).

1. **Entradas**
   - Site e landing: função `lead-intake`, com as fontes em `private.eva_lead_intake_sources` (domínios permitidos e número do WhatsApp).
   - Meta Lead Ads: função `meta-leads-webhook`. Secrets: `META_LEADS_VERIFY_TOKEN`, `META_APP_SECRET`, `META_PAGE_ACCESS_TOKEN`, `META_GRAPH_API_VERSION` (opcional).
   - Link de WhatsApp com código de origem (`EVA-XXXXXX`).
2. **Chaves**
   - `eva.lead_capture_ads`: aceita o lead no CRM. Desligada, a entrada responde "desligado".
   - `eva.ad_lead_approach`: depois de criar o lead, a Eva abre a conversa pelo chip e pelo agente receptivo da fonte. Desligada, nada é enviado.
3. **Conferir**: `public.crm_lead_acquisition_touches` (cada entrada e o que aconteceu com a primeira mensagem) e o evento `lead.created` no `eva_event_ledger`.
4. **Desligar**: `eva.lead_capture_ads` em `false` (para de aceitar lead) e/ou `eva.ad_lead_approach` em `false` (para de abordar).
5. **Ponto em aberto**: o Manual marca "lead de anúncio abordado pela Eva" como em construção, mas a flag está ligada na MobiMedical. O dono confirma se o selo muda.

## 16. Acesso ao portal do paciente por CPF

Regra do dono: o cliente entra com o **CPF**. O código de acesso vai pelo **WhatsApp**. Quando a conta tem e-mail confirmado, o mesmo código vai também por e-mail, só como redundância.

1. **Chave**: `eva.patient_auth_email_code`. **Desligada** (padrão e em produção). Sem ela, o e-mail não recebe código e a redundância não existe.
2. **Contas antigas sem celular**: uma lista fechada, preenchida na migration `20261026500000`. Recebem o código pelo e-mail confirmado e precisam cadastrar o celular, que é confirmado por WhatsApp. Depois disso seguem a regra normal.
3. **Regras**: conta nova nunca nasce sem celular confirmado. O e-mail nunca é canal de cadastro novo. Nada cria conta ou PIN sozinho.
4. **Limites**: 3 pedidos por hora por CPF, 60 segundos entre pedidos, no máximo 5 tentativas por código e validade de 10 minutos.
5. **Desligar**: `eva.patient_auth_email_code` em `false`. O WhatsApp continua funcionando.

## 17. Login da Eva: Site URL

Endereço de produção do login: **https://crm.yattatecnologia.com/login**.

- O que o repositório confirma: o endereço público da produção é `https://crm.yattatecnologia.com` (variável `EVA_PUBLIC_APP_URL` e `EVA_ALLOWED_ORIGINS` do workflow `configure-production-runtime`). O portal do paciente é outro endereço.
- O **Site URL** do Supabase Auth de produção deve ser `https://crm.yattatecnologia.com`. **Não usar endereço da Vercel nem da Lovable.** A homologação usa `https://crm-homolog.yattatecnologia.com`.
- O Site URL é uma configuração do painel do Supabase (Authentication, URL Configuration). **O repositório não a lê**: conferir no painel, a cada mudança de domínio.
