# Reconciliação do inventário backend — 2026-09-12

Esta alteração completa a cobertura documental exigida por `eva-pr156-final-static-preflight.mjs`. O pacote cumulativo não é um manifesto de execução. O baseline histórico `20260817144519`, os estados anteriores e todas as políticas de aplicação permanecem preservados.

Autoridade: Task Capsule operacional v5, hash `ec4f8fa5e9663746302a37a9bb29b41f111def6f5fe9c44856c318852a9220cf`. Baseline Git da frente: `718ff737bf2a838b5a712b7e388119a394e00bcc`.

## Prefixos catalogados

Cada prefixo resolve um único arquivo em `supabase/migrations/`; os nomes abaixo identificam as fontes examinadas.

| Prefixo e migration                                                    | Domínio                                           | Limite de interpretação                                                                                                                   |
| ---------------------------------------------------------------------- | ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `20260909002317_eva_crm_lead_conversation_reconciliation.sql`          | `crm_lead_conversation_reconciliation_20260909`   | Comando governado para reconciliar um lead e sua conversa ativa; catalogar não executa o comando.                                         |
| `20260909025515_eva_product_pipeline_consolidation.sql`                | `crm_product_pipeline_consolidation_20260909`     | Inclui alterações de dados de pipelines e preserva tombstones históricos; não é somente leitura.                                          |
| `20260909050639_eva_clinic_whatsapp_video_command.sql`                 | `clinic_whatsapp_video_command_20260909`          | Contrato de sessão clínica via WhatsApp; não comprova atendimento ou execução de provider.                                                |
| `20260909103000_eva_device_product_routing.sql`                        | `device_product_routing_20260909`                 | Inclui classificação de dados a partir de vínculos existentes inequívocos; exige reconciliação individual.                                |
| `20260909120000_eva_whatsapp_open_invoice_lookup.sql`                  | `finance_whatsapp_open_invoice_20260909`          | Consulta de fatura aberta e suporte de schema; não cria cobrança.                                                                         |
| `20260909175924_mobimedical_billing_activation_command.sql`            | `mobimedical_billing_activation_command_20260909` | Instala comando de controle; catalogar não habilita billing. Referência: `eva-mobimedical-live-billing-activation-capsule-20260909.json`. |
| `20260909195908_claim_specific_agent_message_job.sql`                  | `inbound_claim_and_backpressure_20260911`         | Claim do job explicitamente identificado; não inicia worker ou fila.                                                                      |
| `20260911155057_mobimedical_inbound_queue_backpressure.sql`            | `inbound_claim_and_backpressure_20260911`         | Contratos de controle e limitação de trabalho inbound; não autoriza reativação operacional.                                               |
| `20260911174500_eva_selective_conversation_cutoff_archive.sql`         | `conversation_cutoff_archive_20260911`            | Contrato de arquivo seletivo; catalogar não arquiva conversas.                                                                            |
| `20260911181500_eva_cutoff_archive_requires_no_new_activity.sql`       | `conversation_cutoff_archive_20260911`            | Correção dependente da função anterior, preservando atividade posterior ao corte.                                                         |
| `20260911183500_eva_cutoff_archive_excludes_unreconciled_delivery.sql` | `conversation_cutoff_archive_20260911`            | Correção dependente, preservando conversas com entrega não reconciliada.                                                                  |
| `20260912164008_eva_campaign_provider_receipts.sql`                    | `campaign_provider_receipts_20260912`             | Novo candidato desta frente: evidência privada durável e leitura autorizada, sem envio nem mutação de campanha.                           |

## Reconciliação e publicação

Os onze prefixos históricos foram localizados no checkout, mas este documento não afirma seu estado remoto. Comparar cada um com o histórico e o schema remoto antes de qualquer decisão de aplicação; não reaplicar por nome nem editar migrations históricas. As correções de arquivo mantêm sua ordem e suas dependências.

Somente `20260912164008` constitui o novo candidato de recibos desta frente. O manifesto exato de publicação, a certificação do SHA e a reconciliação remota são independentes deste inventário. Nenhuma Edge Function foi acrescentada ao pacote por esta alteração.

Permanecem `productionMutationAuthorized=false`, `externalEffects=false`, `includeAllMigrationPushForbidden=true`, `productionDryRunRequired=true` e `migrationReconciliationRequired=true`, além das demais proibições originais. Esta reconciliação não autoriza push global de migrations, deploy, ativação de provider, scheduler ou campanhas.

## Validação

A validação afetada é `node scripts/eden/eva-pr156-final-static-preflight.mjs`, seguida da verificação de formatação destes dois arquivos. Um PASS comprova cobertura documental e os outros contratos estáticos verificados pelo script; não comprova aplicação remota. Os resultados efetivos são entregues ao integrador, inclusive qualquer novo bloqueio.
