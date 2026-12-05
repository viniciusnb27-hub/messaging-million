# Migrations: pares retidos para revisão (05/11/2026)

Dos 90 pares "mesma mudança, versão diferente" entre produção e repo, **66 foram renomeados no repo** para a versão de produção (mapa em `docs/operations/migrations-mapa-versoes-prod-repo-20261105.json`). Estes **24 não foram renomeados** e esperam revisão humana. Nada foi escrito em produção.

## A. 11 pares com SQL diferente (não renomear até revisar)

O SQL gravado em produção não é o mesmo do arquivo do repo (hash normalizado: sem comentários, espaços, `;`, `begin/commit`). Renomear daria a impressão de igualdade. Comparação por linha normalizada em 05/11 (somente leitura em `supabase_migrations.schema_migrations`): em 9 dos 11 a diferença é de 1 a 8 linhas e a contagem de DDL (create/alter/drop) é igual nos dois lados; em `cofre_crm_explicit_access` e `voice_one_reactive_reply_control` o repo tem mais linhas que produção.

| Versão prod    | Versão repo    | Nome                                  | Linhas só na prod | Linhas só no repo |
| -------------- | -------------- | ------------------------------------- | ----------------: | ----------------: |
| 20260713024518 | 20260713010728 | create_blast_delivery_queue           |                 1 |                 1 |
| 20260713024521 | 20260713015734 | create_inbound_routing_conflicts      |                 4 |                 4 |
| 20260714051354 | 20260714120000 | crm_erp_commercial_integration        |                 5 |                 5 |
| 20260718172827 | 20260718153950 | unified_campaign_manager              |                 1 |                 1 |
| 20260718172839 | 20260718161527 | legacy_tenant_defaults                |                 1 |                 1 |
| 20260720155242 | 20260720154931 | mobi_medical_supervision              |                 8 |                10 |
| 20260720231233 | 20260720193000 | crm_inbound_lead_queues               |                 4 |                 4 |
| 20260721033258 | 20260721032859 | cofre_crm_explicit_access             |                 7 |                23 |
| 20260829185622 | 20260829000600 | voice_one_reactive_reply_control      |                 4 |                22 |
| 20260829193710 | 20260829000700 | voice_next_inbound_conversation_scope |                 1 |                 1 |
| 20260915021619 | 20260914190000 | eva_client_payment_snapshot           |                 2 |                 2 |

Decisão a tomar, por par: (1) o repo passa a refletir o SQL que produção rodou e o arquivo é renomeado, ou (2) o arquivo fica como está, com a diferença documentada como aceita. Em ambos os casos, nada se aplica em produção.

## B. 13 pares retidos (SQL igual, mas renomear mudaria a ordem de replay ou o escopo do pacote PR156)

Renomear mudaria a posição do arquivo no replay do zero, passando-o por cima de arquivos que usam objetos criados por ele. Aqui o repo foi mantido na ordem atual, que funciona. Verificação estática por nome de objeto; o replay completo só roda no CI.

| Versão prod    | Versão repo    | Nome                                          | Motivo                                                                                                                                                                                     |
| -------------- | -------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 20260713024454 | 20260712150000 | credential_private_schema_and_job_leases      | inverteria a ordem de replay com 20260713010728_create_blast_delivery_queue (device_credentials)                                                                                           |
| 20260718172812 | 20260718153612 | crm_lead_master_multitenant                   | inverteria a ordem de replay com 20260718153950_unified_campaign_manager (crm_empresas, crm_empresa_members, crm_lead_identities)                                                          |
| 20260731073934 | 20260729184000 | supabase_only_platform_access                 | inverteria a ordem de replay com 20260729185105_unify_eva_identity_access (crm_can_view_all_accounts)                                                                                      |
| 20260829183131 | 20260829000500 | expose_voice_worker_service_adapters          | inverteria a ordem de replay com 20260829000700_voice_next_inbound_conversation_scope (eva_voice_transcription_service_resolve_armed_authorization_for_inbound)                            |
| 20260901214810 | 20260815236000 | salvy_foundation_fail_closed                  | cruza o baseline do pacote PR156 (20260817144519): na versao de producao o arquivo passaria a ser post-baseline e exigiria entrar num dominio do pacote; tambem anda 95 posicoes no replay |
| 20260713024507 | 20260712160000 | restrict_browser_credential_columns           | inverteria a ordem de replay com 20260713010728_create_blast_delivery_queue e 20260713015734_create_inbound_routing_conflicts, que seguem retidos                                          |
| 20260713024511 | 20260712170000 | secure_public_simulator_and_agent_credentials | inverteria a ordem de replay com 20260713010728_create_blast_delivery_queue e 20260713015734_create_inbound_routing_conflicts, que seguem retidos                                          |
| 20260713024514 | 20260713010708 | stabilize_blast_and_agent_routing             | mesma inversão; o replay do CI quebrou aqui (`contact_status` sem o valor `processing`)                                                                                                    |
| 20260718172733 | 20260718150804 | crm_financial_supervisor_role                 | inverteria a ordem de replay com 20260718153612_crm_lead_master_multitenant, 20260718153950_unified_campaign_manager e 20260718161527_legacy_tenant_defaults                               |
| 20260829181828 | 20260829000300 | fix_voice_next_inbound_digest_schema          | inverteria a ordem de replay com 20260829000500, 20260829000600 e 20260829000700, que seguem nas versões do repo                                                                           |
| 20260829182438 | 20260829000400 | expose_voice_next_inbound_service_adapter     | inverteria a ordem de replay com 20260829000500, 20260829000600 e 20260829000700, que seguem nas versões do repo                                                                           |
| 20260831065934 | 20260831173000 | eva_product_voice_response_library            | recuaria para antes de 7 arquivos de 20260831 que seguem nas versões do repo                                                                                                               |
| 20260831070133 | 20260831180000 | eva_product_voice_response_audio_storage      | recuaria para antes de 7 arquivos de 20260831 que seguem nas versões do repo                                                                                                               |

Para resolver: ou renomear também os arquivos dependentes, ou criar migration nova compensatória. `20260729184000_supabase_only_platform_access` já está documentada no `docs/production-release-runbook.md` como ordenada de propósito antes das políticas de identidade.

## C. Ordem de replay dos 66 renomeados

Em 06/11 o replay do CI quebrou com as 29 inversões de ordem que os 74 renomeados da primeira versão criavam. Os 8 arquivos que causavam essas inversões voltaram à versão do repo (seção B). Os 66 renomeados não mudam a ordem relativa de nenhum arquivo, então o replay segue a ordem que já funcionava na `main`, sem as 20 migrations arquivadas. O CI do trem continua sendo a prova: replay do zero e pgTAP antes do merge.
