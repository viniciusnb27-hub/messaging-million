# Eva — modelo integrado (contrato único entre frentes) — 26/10/2026

> **Princípio máximo do dono:** o foco da Eva é sempre **vender e gerenciar o que entregamos**, gerando receita e expandindo o negócio. Padronização, infra e arquitetura são o meio. Em conflito de prioridade, ganha o que destrava a venda e o controle do negócio: **funil, cobrança, ativação do cliente e painéis da Diretoria**.

Fonte: contrato da coordenação (sessão "Eva project analysis e setup"), mais o que já existe em `main` (f5ac1ee2).
Vale para: cortesia, degustação, painéis, captação, landing, conversões, status na LSX, ROI, abordagem, manual, aquisição e segurança.
Regra de ouro: **uma regra mora num lugar só**. Quem precisa dela lê a função/tabela do dono; não recalcula.

## 1. Status do cliente (fonte única)

Cliente = linha de `public.crm_leads` (todas as FKs `client_id` já apontam para ela). Lead e cliente são o mesmo agregado.

```sql
public.eva_client_status(p_empresa uuid, p_client_ids uuid[] default null)
returns table(client_id uuid, status text, status_since timestamptz, detail jsonb)
-- stable; p_client_ids nulo = todos os clientes visíveis ao chamador
```

- Dona: frente **Cortesia** (migration `20261026200000`). Ninguém mais cria função de status.
- Status (sem acento, 8): `DEGUSTACAO`, `CORTESIA`, `PAGANTE`, `DEPENDENTE`, `INADIMPLENTE`, `SUSPENSO`, `CANCELADO`, `OPORTUNIDADE`.
  Lead ativo que nunca teve degustação, cortesia nem plano é `OPORTUNIDADE` (20261026310000); lead arquivado fica sem status (fora do funil).
- Precedência: CANCELADO > SUSPENSO > INADIMPLENTE > PAGANTE > DEPENDENTE > CORTESIA > DEGUSTACAO > OPORTUNIDADE.
- **Decisão do dono (26/10):** degustação ou cortesia que acaba sem pagamento vira `OPORTUNIDADE`, nunca `CANCELADO`. CANCELADO é só quem tinha plano pago e cancelou.
- `detail`: `trial_until`, `courtesy_until`, `overdue_since`, `holder_client_id`, `lsx_active`, `lsx_plan_tag`.
- Derivado, nunca gravado à mão. Cortesia e degustação gravam o próprio registro e um evento; o status sai deles.

### De onde cada status sai (não reescrever a regra financeira)

| Status                             | Fonte que já existe                                                                                                                                                        |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PAGANTE / INADIMPLENTE / CANCELADO | `private.eva_patient_plan_financial_state` (última versão: `20261024270600`). `financialStatus` PAGANTE → PAGANTE; ATRASADO → INADIMPLENTE; CANCELADO → CANCELADO          |
| SUSPENSO                           | INADIMPLENTE com carência vencida (contrato `suspended`)                                                                                                                   |
| DEPENDENTE                         | `role='dependent'` no mesmo estado financeiro (`holder_client_id` no detail)                                                                                               |
| CORTESIA                           | `private.eva_clinic_courtesies` ATIVA, `ends_at > now()`, flag `eva.clinic_courtesy`                                                                                       |
| DEGUSTACAO                         | `private.eva_clinic_trial_active(p_empresa) → client_id, trial_until, kind ('CONSULTA'\|'DIAS')`, sobre `private.eva_clinic_trial_provisionings` (dona: frente Degustação) |
| OPORTUNIDADE                       | teve degustação ou cortesia (encerrada) e nenhum dos status acima                                                                                                          |

Hoje a cortesia devolve `financialStatus='PAGANTE'` com `billingMode='COURTESY'` (`20261025220000`). Na função única isso vira `CORTESIA`. Quem lê `financialStatus` para decidir cobrança/LSX passa a ler `eva_client_status`.

**Ponto de atenção (segurança):** cortesia e degustação estão no schema `private`, que `authenticated` não lê. "Security invoker com RLS" só funciona se a função ler por um wrapper `private` restrito ao tenant do chamador (`eva_patient_plan_scope`/papel de staff). Se for DEFINER, justificar no PR e GRANT só para `authenticated` com checagem de empresa (AGENTS.md). Revisão humana: financeiro + tenant.

### Mapeamento LSX

`private.eva_client_status_lsx_map(status text primary key, lsx_active boolean, lsx_plan_tag text)` — dona: frente Cortesia; quem aplica: frente Status na LSX.

| Status                            | LSX                                                     |
| --------------------------------- | ------------------------------------------------------- |
| PAGANTE, DEPENDENTE               | ativo, plano do contrato (`providerPlanId` 203/204/206) |
| CORTESIA                          | ativo, plano 203                                        |
| DEGUSTACAO                        | ativo, plano 207 (1 consulta ou 7 dias)                 |
| INADIMPLENTE                      | ativo só durante a carência                             |
| SUSPENSO, CANCELADO, OPORTUNIDADE | inativo                                                 |

## 2. Quem obedece ao status

| Ponto                         | PAGANTE                                                                           | INADIMPLENTE                     | SUSPENSO    | CORTESIA / DEPENDENTE / DEGUSTACAO | CANCELADO |
| ----------------------------- | --------------------------------------------------------------------------------- | -------------------------------- | ----------- | ---------------------------------- | --------- |
| Cobrança / renovação Asaas    | normal                                                                            | segue                            | segue       | **nunca** cobrança individual      | nada      |
| Régua (`eva.billing_dunning`) | lembrete                                                                          | recuperação até voltar a PAGANTE | recuperação | não                                | não       |
| Follow-up                     | sim                                                                               | sim (opt-out manda)              | sim         | sim (conversão para PAGANTE)       | não       |
| Campanha / disparo            | sim                                                                               | sim                              | sim         | sim                                | não       |
| LSX                           | ativo                                                                             | carência                         | inativo     | ativo                              | inativo   |
| Comissão                      | só em `payment.received` de PAGANTE, para o dono do lead com `gera_comissao=true` | não                              | não         | **não**                            | não       |

- Os 32 importados da LSX ficam em CORTESIA. O dono revisa um a um. Ninguém revoga em lote.
- `OPORTUNIDADE`: sem cobrança, sem régua, inativo na LSX, **recebe oferta do plano, follow-up e campanha** até comprar ou pedir para sair (opt-out). Sem comissão.
- `courtesy.revoked` / `trial.ended` sem pagamento → `status.changed` para OPORTUNIDADE (ou PAGANTE, se houver contrato pago).

### Carência, vencimento da cortesia e paga por fora (revisão de 25/10, `20261026490000`–`490400`)

- **Carência (configurável):** padrão de **10 dias** depois do vencimento mais antigo em aberto. Fica em `private.eva_client_status_settings.suspension_grace_days` (0 a 60 por empresa); a Diretoria muda por `public.eva_client_status_grace_set(empresa, dias, motivo)` (evento `client_status.grace_changed`) e membros leem por `public.eva_client_status_settings(empresa)`. Do vencimento + 1 até o vencimento + carência o cliente é INADIMPLENTE (CRM recupera, LSX segue ativa); no dia seguinte é **SUSPENSO** e perde o acesso na LSX pela reconciliação existente. `detail.suspension_on` traz o primeiro dia de SUSPENSO. Contrato `suspended` continua SUSPENSO na hora. A parcela avulsa do upgrade nunca conta como vencimento.
- **Cortesia vencendo:** nenhuma cortesia em vigor corta acesso sozinha no vencimento sem alerta. O worker da fila LSX da cortesia (a cada 60 s) alerta a Diretoria **7 dias antes** de cada vencimento (`private.eva_clinic_courtesy_expiry_alerts`, item `clinic_courtesy_ending_soon` em `eva_data_quality_issues` e item crítico `courtesy:ending_soon` no painel de saúde). Fim efetivo = `greatest(fim, alerta + min(7 dias, duração) − 1 h)`; sem alerta, a cortesia segue em vigor até o alerta sair.
- **Paga por fora (sem cobrança pela Eva):** a Diretoria marca ou desmarca a cortesia ATIVA de um paciente por vez (`public.eva_clinic_courtesy_paid_externally_set`, motivo obrigatório, evento `courtesy.paid_externally` / `courtesy.paid_externally_off`). Mantém CORTESIA (`detail.courtesy_paid_externally=true`), plano 203 na LSX com validade móvel mensal e o pronto atendimento. Nunca gera cobrança individual nem comissão.
- **Cortesia que termina sem pagamento** continua virando `OPORTUNIDADE`, nunca `CANCELADO`. `CANCELADO` não recebe nada.
- **Upgrade com Asaas pendente:** enquanto o upgrade aplicado não tiver `provider_sync_status=DONE`, o recebimento no mensal antigo é aceito (o ciclo assume o valor cobrado; item `patient_plan_upgrade_old_value_accepted` com a diferença). A partir da 3ª tentativa sem DONE, item `patient_plan_upgrade_subscription_sync_delayed` (antes do REVIEW da 10ª) e item crítico `finance:upgrade_sync_delayed`.
- Opt-out (`20261026190600`, por produto) vence qualquer status.

## 3. Eventos canônicos (`public.eva_event_ledger`)

Colunas já existentes: `empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload, correlation_id, causation_id, actor_user_id`.
Padrão: `aggregate_type='client'`, `aggregate_id=crm_leads.id`. Payload sem dado pessoal em texto (sem nome, CPF, telefone).

| event_type                              | Quem grava                              | payload mínimo                                     |
| --------------------------------------- | --------------------------------------- | -------------------------------------------------- |
| `lead.created`                          | Captação (todos os canais)              | `channel`, `owner`, `utm`, `campaign_id`, `source` |
| `lead.owner_changed`                    | Painéis (RPC de troca de dono)          | `owner_before`, `owner_after`, `reason`            |
| `trial.started` / `trial.ended`         | Degustação                              | `trial_id`, `kind`, `trial_until` / `end_reason`   |
| `courtesy.granted` / `courtesy.revoked` | Cortesia (Diretoria)                    | `courtesy_id`, `courtesy_until`, `authorized_by`   |
| `payment.received` / `payment.overdue`  | Financeiro (webhook Asaas já existente) | `contract_id`, `installment_id`, `payment_id`      |
| `status.changed`                        | Função única (só ela)                   | `status_before`, `status_after`, `cause_event_id`  |
| `consultation.used`                     | Clínica (sessão LSX concluída)          | `session_id`, `access_kind` (PAID/TRIAL/COURTESY)  |

- `status.changed` grava-se quando um dos eventos acima muda o resultado de `eva_client_status`; `causation_id` = evento causador.
- Conversões (Meta/Google), ROI, painéis e manual **leem** estes eventos; não criam eventos próprios para o mesmo fato.
- `actor_user_id` nulo = Eva/sistema; `payload.source` diz qual (`webhook_asaas`, `eva_agent`, `landing`, ...).

## 4. Dono, canal e centro de custo do lead (dona: frente Painéis)

- Canal: `ANUNCIO_META, ANUNCIO_GOOGLE, SITE, LANDING, REDES, WHATSAPP, INDICACAO, IMPORTACAO_LSX, VENDEDOR, REVENDA, FRANQUIA`.
- Dono: `EVA_INTERNO`, `VENDEDOR:<user_id>`, `REVENDA:<id>`, `FRANQUIA:<id>`. `crm_leads.assigned_seller_id` continua existindo e fica coerente com `VENDEDOR:<id>`.
- Por lead: `utm_source, utm_medium, utm_campaign, utm_content, utm_term`, `campaign_id`, `cost_center_id` (centro de custo do financeiro v11), `gera_comissao boolean`, `comissao_para`.
- Painéis publica o nome da tabela/view no PR e em `paineis-contrato.md` na pasta de notas. Até lá, todos consomem por **um** adaptador.
- Captação grava canal/UTM na criação; troca de dono só pela RPC da Painéis (que emite `lead.owner_changed`).

## 5. Flags (todas nascem OFF; dono liga)

| Flag                              | Dona          |
| --------------------------------- | ------------- |
| `eva.clinic_courtesy` (existente) | Cortesia      |
| `eva.clinic_trial`                | Degustação    |
| `eva.lead_capture_ads`            | Captação      |
| `eva.ads_conversions`             | Conversões    |
| `eva.lsx_status_autoapply` (#816) | Status na LSX |
| `eva.ad_lead_approach`            | Abordagem     |
| `eva.ads_spend_import` (#809)     | ROI           |
| `eva.diretoria_cancel_asaas`      | Diretoria F7  |

Flag sem dona nesta tabela = recusada na revisão. Nome novo: registrar aqui no mesmo PR.

## 6. Faixas de migration

Produção recusa versão menor que a última aplicada (hoje `20261026170000`; trem 12 em `20261026190000–190700`).

| Faixa            | Frente                                                       |
| ---------------- | ------------------------------------------------------------ |
| `2026102620xxxx` | Cortesia / status único (primeira: as outras dependem dela)  |
| `2026102621xxxx` | Degustação                                                   |
| `2026102622xxxx` | Painéis (dono, canal, centro de custo)                       |
| `2026102623xxxx` | Captação                                                     |
| `2026102624xxxx` | Conversões Meta/Google                                       |
| `2026102625xxxx` | Status na LSX                                                |
| `2026102626xxxx` | ROI                                                          |
| `2026102627xxxx` | Abordagem                                                    |
| `2026102628xxxx` | (livre; a Segurança #801 foi para `20261026195000`, trem 13) |
| `2026102629xxxx` | Aquisição                                                    |

- Migration só aditiva/compensatória. Frente que depende de outra não referencia objeto que ainda não está em `main`.
- Teste PR156: só o do trem.
- **Trem 13 antes do 14:** a segurança (#801) vai em `20261026195000`, abaixo das faixas do trem 14. Em `28xxxx`, ela faria a produção recusar as faixas `20`–`27`.
- **Quem escorrega para o trem seguinte renumera** para depois da maior versão já publicada; senão a produção recusa. Por isso a faixa `20` (status único) precisa entrar no primeiro trem que levar qualquer faixa `21`–`29`.
- Trem 15 (Meta Ads, Google Ads, WhatsApp oficial): `20261027xxxxxx`, depois de todo o trem 14.

## 7. Princípios do dono

- A Eva é toda integrada: cada decisão ajusta o sistema inteiro.
- Diretoria é o hub de gestão diária; função nova ganha lugar lá, com atalho no Cockpit.
- Números de fonte única: Cockpit, BI, Aquisição, Financeiro e CRM batem.
- Filtros padrão: empresa/produto, período, canal, dono e status.
- Celular (375px) e desktop (1440px) perfeitos; e2e nos dois. Landing: Lighthouse mobile ≥ 90.

## 8. Checklist de revisão de PR (arquiteta de integração)

1. Duplicação de status (case/when próprio sobre PAGANTE/CORTESIA etc.).
2. Regra divergente da seção 2.
3. Evento faltando (seção 3) ou evento novo para fato já coberto.
4. Migration fora da faixa ou menor que a última aplicada.
5. Flag sem dona (seção 5).
6. RPC DEFINER sem justificativa / tabela sem RLS.
