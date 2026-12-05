#!/usr/bin/env node
/**
 * Builds a disposable, local-only Supabase migration reconciliation workspace.
 *
 * This intentionally never calls Supabase.  The only linked command it prints is
 * the required future `db push --dry-run`; a non-dry-run push, `migration repair`,
 * and `--include-all` are deliberately absent from both the CLI surface and this
 * implementation.
 */
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const ROOT = process.cwd();
const SOURCE_REF = process.env.EVA_PR156_RECONCILE_SOURCE_REF || "origin/main";
const WORKSPACE_MARKER = ".eva-pr156-ephemeral-reconciliation.json";
const FORBIDDEN_W0 = new Set(["20260817144041", "20260817144412", "20260817144519"]);
const BACKEND_PACKAGE = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const REMOTE_RECONCILIATION =
  "docs/eden/evidence/PR156-REMOTE-MIGRATION-RECONCILIATION-20260820.json";
const MISSING_SOURCE = "docs/eden/evidence/PR156-REMOTE-MISSING-15-SOURCE-RECOVERY-20260820.json";
const REMOTE_COMMON = "docs/eden/evidence/PR156-REMOTE-MIGRATION-COMMON-VERSIONS-20260820.json";
const AUDITED_STATEMENTS =
  "docs/eden/evidence/PR156-REMOTE-15-STATEMENTS-AUDITED-EXPORT-20260820.json";
const SEPTEMBER_REMOTE_ALIASES = "docs/eden/evidence/PR156-SEPTEMBER-REMOTE-ALIASES-20260920.json";
const SEPTEMBER21_REMOTE_ALIASES =
  "docs/eden/evidence/PR156-SEPTEMBER21-REMOTE-ALIASES-20260922.json";
// Single source for the repo-versus-production version pairs. Pairs with status
// "renomeado" had their repository file renamed to the production version, so
// the candidate version IS the remote version and needs no alias.
const VERSION_MAP = "docs/operations/migrations-mapa-versoes-prod-repo-20261105.json";
const PR156_PROJECT_REF = "cuzhggjtfamlhdvbzafj";
// Run 32426008030 was interrupted only after these three reviewed migrations
// committed remotely. This is a release-specific recovery boundary, not a
// general allowance for partial histories: every other candidate must remain
// absent until the governed linked dry-run proves it is pending.
const VERIFIED_REMOTE_CANDIDATE_PREFIX = [
  "20260817223000",
  "20260818073000",
  "20260818189900",
  "20260826203553",
];
const DEFERRED_UNACTIVATED_CANDIDATE_VERSIONS = new Set(["20260821000000"]);
// These reviewed migrations were first committed with timestamps that
// precede already-applied production history.  Supabase correctly refuses to
// insert them into that history without `--include-all`; doing so would alter
// the meaning of an immutable remote ledger.  They are therefore explicitly
// withheld only when a fetched remote tail is newer.  A later, separately
// reviewed forward migration is required to introduce any of their schema or
// metadata changes to an already-advanced production database.
const DEFERRED_REMOTE_BACKFILL_CANDIDATES = new Map([
  ["20260901025815", "supabase/migrations/20260901025815_eva_conversation_control_authority.sql"],
  ["20260901180014", "supabase/migrations/20260901180014_supervisor_team_scope_prelaunch.sql"],
  [
    "20260901192115",
    "supabase/migrations/20260901192115_supervisor_customer360_scope_hardening.sql",
  ],
]);
const NEVER_APPLY_HISTORICAL_CANDIDATE_VERSIONS = new Set([
  "20260901025815",
  "20260901180014",
  "20260901192115",
]);
// Production has a forward-only, timestamped publication of this voice chain.
// Treat each pair as one logical migration only when the exact replacement
// version is present in the fetched remote inventory; never repair history or
// use --include-all to insert the superseded version before later migrations.
const REMOTE_EQUIVALENT_CANDIDATE_VERSIONS = new Map([
  ["20260829000500", ["20260829183131", "expose_voice_worker_service_adapters"]],
  ["20260829000600", ["20260829185622", "voice_one_reactive_reply_control"]],
  ["20260829000700", ["20260829193710", "voice_next_inbound_conversation_scope"]],
]);
// Scoped reconciliation is an explicit release capability, not a caller-defined
// filter.  Keep the approved domain and its exact forward migration together so
// a typo or a broadened package entry cannot silently change an apply set.
const RECONCILE_DOMAIN_SCOPES = new Map([
  [
    "patient_separate_principal_20261011",
    [
      "mobimedical_patient_separate_principal_20261011",
      ["20261011032235", "20261011032236", "20261011232100"],
    ],
  ],
  [
    "patient_principal_self_scope_20261015",
    ["patient_principal_self_scope_20261015", ["20261015060000"]],
  ],
  ["eva_release2_20261016", ["eva_release2_20261016", ["20261017000000", "20261017000100"]]],
  ["eva_portal_empresa_20261017", ["eva_portal_empresa_20261017", ["20261017120000"]]],
  ["patient_account_pin_20261018", ["patient_account_pin_20261018", ["20261018010000"]]],
  [
    "patient_contract_terms_20261019",
    ["patient_contract_terms_20261019", ["20261019140000", "20261019140100", "20261019140200"]],
  ],
  ["patient_contract_asaas_20261019", ["patient_contract_asaas_20261019", ["20261019160000"]]],
  [
    "patient_registration_cpf_in_use_20261019",
    ["patient_registration_cpf_in_use_20261019", ["20261019180000"]],
  ],
  [
    "eva_contract_fine_no_commission_20261019",
    ["eva_contract_fine_no_commission_20261019", ["20261019200000"]],
  ],
  ["eva_escala_indices_20261019", ["eva_escala_indices_20261019", ["20261020010000"]]],
  ["eva_escala_rls_20261019", ["eva_escala_rls_20261019", ["20261020010100"]]],
  ["eva_collaborator_benefit_20261019", ["eva_collaborator_benefit_20261019", ["20261019210000"]]],
  ["eva_crm_conversa_empresa_20261020", ["eva_crm_conversa_empresa_20261020", ["20261019230000"]]],
  ["patient_postpaid_lives_20261019", ["patient_postpaid_lives_20261019", ["20261019170000"]]],
  [
    "patient_privacy_policy_v2_20261019",
    ["patient_privacy_policy_v2_20261019", ["20261019190000"]],
  ],
  ["eva_limpeza_dados_teste_20261019", ["eva_limpeza_dados_teste_20261019", ["20261019220000"]]],
  ["eva_bancos_indices_20261020", ["eva_bancos_indices_20261020", ["20261020200000"]]],
  ["eva_lsx_sync_retry_20261020", ["eva_lsx_sync_retry_20261020", ["20261019230300"]]],
  ["eva_pospago_cobranca_20261020", ["eva_pospago_cobranca_20261020", ["20261019230200"]]],
  ["eva_financeiro_datas_sp_20261020", ["eva_financeiro_datas_sp_20261020", ["20261019230100"]]],
  [
    "eva_finance_activation_grant_20261020",
    ["eva_finance_activation_grant_20261020", ["20261020200100"]],
  ],
  ["eva_inbound_reset_cutoff_20261020", ["eva_inbound_reset_cutoff_20261020", ["20261020210000"]]],
  ["eva_demais_private_rpc_20261020", ["eva_demais_private_rpc_20261020", ["20261020230200"]]],
  [
    "eva_chip_integracoes_private_rpc_20261020",
    ["eva_chip_integracoes_private_rpc_20261020", ["20261020230100"]],
  ],
  ["eva_salvy_private_rpc_20261020", ["eva_salvy_private_rpc_20261020", ["20261020230000"]]],
  [
    "eva_finance_contract_scope_trigger_fix_20261022",
    ["eva_finance_contract_scope_trigger_fix_20261022", ["20261023142200"]],
  ],
  [
    "eva_permissoes_authenticated_20261020",
    ["eva_permissoes_authenticated_20261020", ["20261020240000"]],
  ],
  [
    "eva_finance_asaas_sandbox_20261022",
    ["eva_finance_asaas_sandbox_20261022", ["20261023142300"]],
  ],
  ["eva_clevel_self_confirm_20261023", ["eva_clevel_self_confirm_20261023", ["20261023120000"]]],
  ["eva_clevel_bi_20261021", ["eva_clevel_bi_20261021", ["20261023145000"]]],
  [
    "eva_patient_plan_dependent_remove_20261023",
    ["eva_patient_plan_dependent_remove_20261023", ["20261023142400"]],
  ],
  [
    "eva_venda_mobimedical_20261022",
    [
      "eva_venda_mobimedical_20261022",
      [
        "20261023110000",
        "20261023110100",
        "20261023110200",
        "20261023110300",
        "20261023110400",
        "20261023110500",
        "20261023110600",
        "20261023110700",
        "20261023110800",
      ],
    ],
  ],
  [
    "eva_patient_plan_scope_reuse_lead_20261019",
    ["eva_patient_plan_scope_reuse_lead_20261019", ["20261019230050"]],
  ],
  ["eva_patient_plan_change_20261023", ["eva_patient_plan_change_20261023", ["20261023142000"]]],
  [
    "eva_patient_plan_family_extra_20261023",
    ["eva_patient_plan_family_extra_20261023", ["20261023142100"]],
  ],
  [
    "eva_cancelamento_cobranca_20261020",
    ["eva_cancelamento_cobranca_20261020", ["20261019230400"]],
  ],
  [
    "eva_vendedor_proposta_20261019",
    ["eva_vendedor_proposta_20261019", ["20261019130000", "20261019130100"]],
  ],
  ["patient_privacy_policy_20261017", ["patient_privacy_policy_20261017", ["20261017130000"]]],
  [
    "executive_bi_unit_results_20261018",
    ["executive_bi_unit_results_20261018", ["20261019150000"]],
  ],
  ["eva_franquia_vendas_20261018", ["eva_franquia_vendas_20261018", ["20261019130200"]]],
  [
    "eva_hardening_supabase_20261020",
    ["eva_hardening_supabase_20261020", ["20261020100000", "20261020100100", "20261020100200"]],
  ],
  ["eva_salvy_uazapi_20261016", ["eva_salvy_uazapi_20261016", ["20261018000000"]]],
  ["eva_dispatch_capacity_20261020", ["eva_dispatch_capacity_20261020", ["20261020000300"]]],
  ["eva_warmup_engine_20261020", ["eva_warmup_engine_20261020", ["20261020000200"]]],
  ["eva_automind_warmup_20261020", ["eva_automind_warmup_20261020", ["20261020220000"]]],
  ["eva_chip_health_20261020", ["eva_chip_health_20261020", ["20261020000100"]]],
  ["eva_handoff_b2b_20261020", ["eva_handoff_b2b_20261020", ["20261020000400"]]],
  ["eva_chip_pipeline_20261020", ["eva_chip_pipeline_20261020", ["20261020000000"]]],
  [
    "patient_pa_session_recovery_20261019",
    ["patient_pa_session_recovery_20261019", ["20261019120000"]],
  ],
  [
    "eva_mvp_consolidation_20261016",
    [
      "eva_mvp_consolidation_20261016",
      [
        "20261015060100",
        "20261015060200",
        "20261015060300",
        "20261015060400",
        "20261015060500",
        "20261015060600",
        "20261015065849",
        "20261016020000",
      ],
    ],
  ],
  [
    "mobimedical_auth_reconcile_20261009",
    ["mobimedical_auth_reconcile_20261009", ["20261009032153", "20261012000100"]],
  ],
  ["mobimedical_crm_archive_20261008", ["mobimedical_crm_archive_20261008", ["20261008191500"]]],
  [
    "patient_otp_verification_recovery_20261008",
    ["patient_otp_verification_recovery_20261008", ["20261008170533"]],
  ],
  ["patient_pf_pj_entry_20261008", ["patient_pf_pj_entry_20261008", ["20261008130534"]]],
  ["patient_trial_entry_20261008", ["patient_trial_entry_20261008", ["20261008053857"]]],
  [
    "patient_cpf_entry_20261008",
    ["patient_cpf_entry_20261008", ["20261008081046", "20261008084024"]],
  ],
  ["patient_finance_scoped_20261008", ["patient_finance_scoped_20261008", ["20261007215218"]]],
  [
    "patient_plan_checkout_20261007",
    [
      "patient_plan_checkout_20261007",
      [
        "20261007050310",
        "20261007053601",
        "20261007170603",
        "20261007174626",
        "20261007193327",
        "20261007193930",
        "20261007201959",
      ],
    ],
  ],
  ["patient_limited_first_access", ["patient_limited_first_access", ["20261007013800"]]],
  ["patient_verified_identity", ["patient_verified_identity", ["20261005152216"]]],
  [
    "patient_self_registration_20260928",
    ["patient_self_registration_20260928", ["20260928180813", "20260930225524", "20261004013427"]],
  ],
  ["patient_native_auth", ["patient_native_auth", ["20261004045830"]]],
  [
    "patient_registration_native_session",
    ["patient_registration_native_session", ["20261005013511"]],
  ],
]);
const RECONCILE_DOMAIN_SCOPE = process.env.EVA_PR156_RECONCILE_DOMAIN_SCOPE || "";

// A release train spans the backend package domains of many PRs. Its member
// domains and exact versions come from the release spec at the release SHA, so
// the final PR list is one edit of the spec.
const TREM_SPECS = new Map([
  ["eva_trem_unico_20261023", "docs/eden/specs/eva-trem-unico-release-20261023.json"],
  ["eva_trem_2_20261023", "docs/eden/specs/eva-trem-2-release-20261023.json"],
  ["eva_trem_3_20261023", "docs/eden/specs/eva-trem-3-release-20261023.json"],
  ["eva_trem_4_20261024", "docs/eden/specs/eva-trem-4-release-20261024.json"],
  ["eva_trem_5_20261024", "docs/eden/specs/eva-trem-5-release-20261024.json"],
  ["eva_trem_8_20261024", "docs/eden/specs/eva-trem-8-release-20261024.json"],
  ["eva_trem_9_20261024", "docs/eden/specs/eva-trem-9-release-20261024.json"],
  ["eva_trem_10_20261025", "docs/eden/specs/eva-trem-10-release-20261025.json"],
  ["eva_trem_lsx_cadastro_20261025", "docs/eden/specs/eva-trem-lsx-cadastro-release-20261025.json"],
  ["eva_trem_lsx_telefone_20261025", "docs/eden/specs/eva-trem-lsx-telefone-release-20261025.json"],
  ["eva_trem_11_20261025", "docs/eden/specs/eva-trem-11-release-20261025.json"],
  ["eva_trem_12_20261025", "docs/eden/specs/eva-trem-12-release-20261025.json"],
  ["eva_trem_13_20261026", "docs/eden/specs/eva-trem-13-release-20261026.json"],
  ["eva_trem_15_20261026", "docs/eden/specs/eva-trem-15-release-20261026.json"],
  ["eva_trem_16_20261026", "docs/eden/specs/eva-trem-16-release-20261026.json"],
  ["eva_trem_17_20261026", "docs/eden/specs/eva-trem-17-release-20261026.json"],
  ["eva_trem_18_20261026", "docs/eden/specs/eva-trem-18-release-20261026.json"],
  ["eva_trem_19_20261026", "docs/eden/specs/eva-trem-19-release-20261026.json"],
  ["eva_trem_20_20261026", "docs/eden/specs/eva-trem-20-release-20261026.json"],
  ["eva_trem_21_20261026", "docs/eden/specs/eva-trem-21-release-20261026.json"],
  ["eva_trem_22_20261026", "docs/eden/specs/eva-trem-22-release-20261026.json"],
  ["eva_trem_24_20261026", "docs/eden/specs/eva-trem-24-release-20261026.json"],
  ["eva_trem_25_20261026", "docs/eden/specs/eva-trem-25-release-20261026.json"],
  ["eva_trem_26_20261027", "docs/eden/specs/eva-trem-26-release-20261027.json"],
  ["eva_trem_27_20261027", "docs/eden/specs/eva-trem-27-release-20261027.json"],
  ["eva_trem_28_20261027", "docs/eden/specs/eva-trem-28-release-20261027.json"],
  ["eva_trem_29_20261027", "docs/eden/specs/eva-trem-29-release-20261027.json"],
  ["eva_trem_30_20261027", "docs/eden/specs/eva-trem-30-release-20261027.json"],
  ["eva_trem_31_20261029", "docs/eden/specs/eva-trem-31-release-20261029.json"],
  ["eva_trem_32_20261029", "docs/eden/specs/eva-trem-32-release-20261029.json"],
  ["eva_trem_33_20261029", "docs/eden/specs/eva-trem-33-release-20261029.json"],
  ["eva_trem_34_20261027", "docs/eden/specs/eva-trem-34-release-20261027.json"],
  ["eva_trem_unico_20261028", "docs/eden/specs/eva-trem-unico-release-20261028.json"],
  ["eva_trem_41_20261028", "docs/eden/specs/eva-trem-41-release-20261028.json"],
  ["eva_trem_42_20261028", "docs/eden/specs/eva-trem-42-release-20261028.json"],
  ["eva_trem_43_20261028", "docs/eden/specs/eva-trem-43-release-20261028.json"],
  ["eva_trem_44_20261028", "docs/eden/specs/eva-trem-44-release-20261028.json"],
  ["eva_trem_45_20261029", "docs/eden/specs/eva-trem-45-release-20261029.json"],
  ["eva_trem_47_20261029", "docs/eden/specs/eva-trem-47-release-20261029.json"],
  ["eva_trem_48_20261029", "docs/eden/specs/eva-trem-48-release-20261029.json"],
  ["eva_trem_49_20261029", "docs/eden/specs/eva-trem-49-release-20261029.json"],
  ["eva_trem_50_20261029", "docs/eden/specs/eva-trem-50-release-20261029.json"],
  ["eva_trem_51_20261029", "docs/eden/specs/eva-trem-51-release-20261029.json"],
  ["eva_trem_52_20261029", "docs/eden/specs/eva-trem-52-release-20261029.json"],
  ["eva_trem_53_20261030", "docs/eden/specs/eva-trem-53-release-20261030.json"],
  ["eva_trem_54_20261030", "docs/eden/specs/eva-trem-54-release-20261030.json"],
  [
    "eva_trem_cadastro_codigo_20261030",
    "docs/eden/specs/eva-trem-cadastro-codigo-release-20261030.json",
  ],
  [
    "eva_trem_whatsapp_flutuante_20261031",
    "docs/eden/specs/eva-trem-whatsapp-flutuante-release-20261031.json",
  ],
  [
    "eva_trem_rotulo_clinica_20261107",
    "eva_trem_visao_clevel_20261107",
    "docs/eden/specs/eva-trem-rotulo-clinica-release-20261107.json",
  ],
  ["eva_trem_funil_site_20261031", "docs/eden/specs/eva-trem-funil-site-release-20261031.json"],
  ["eva_trem_gf_20261103", "docs/eden/specs/eva-trem-gf-release-20261103.json"],
  ["eva_trem_mobile_20261103", "docs/eden/specs/eva-trem-mobile-release-20261103.json"],
  ["eva_trem_eva_20261104", "docs/eden/specs/eva-trem-eva-release-20261104.json"],
  [
    "eva_trem_saude_mental_2_20261104",
    "docs/eden/specs/eva-trem-saude-mental-2-release-20261104.json",
  ],
  ["eva_trem_clinica_20261104", "docs/eden/specs/eva-trem-clinica-release-20261104.json"],
  [
    "eva_trem_site_cadastro_20261030",
    "docs/eden/specs/eva-trem-site-cadastro-release-20261030.json",
  ],
  ["eva_trem_meta_abas_20261105", "docs/eden/specs/eva-trem-meta-abas-release-20261105.json"],
  [
    "eva_trem_open_delivery_20261107",
    "docs/eden/specs/eva-trem-open-delivery-release-20261107.json",
  ],
  ["eva_trem_whatsapp_t2_20261107", "docs/eden/specs/eva-trem-whatsapp-t2-release-20261107.json"],
  ["eva_trem_whatsapp_t1_20261107", "docs/eden/specs/eva-trem-whatsapp-t1-release-20261107.json"],
  ["eva_trem_dono_lead_20261105", "docs/eden/specs/eva-trem-dono-lead-release-20261105.json"],
  ["eva_trem_vender_20261106", "docs/eden/specs/eva-trem-vender-release-20261106.json"],
  ["eva_trem_dinheiro_20261105", "docs/eden/specs/eva-trem-dinheiro-release-20261105.json"],
  ["eva_trem_voz_20261106", "docs/eden/specs/eva-trem-voz-release-20261106.json"],
  ["eva_trem_4_20261108", "docs/eden/specs/eva-trem-4-release-20261108.json"],
  ["eva_trem_5_20261108", "docs/eden/specs/eva-trem-5-release-20261108.json"],
  ["eva_trem_3_20261108", "docs/eden/specs/eva-trem-3-release-20261108.json"],
  ["eva_trem_lote2_20261108", "docs/eden/specs/eva-trem-lote2-release-20261108.json"],
  ["eva_trem_torre_20261107", "docs/eden/specs/eva-trem-torre-release-20261107.json"],
  ["eva_trem_funis_20261107", "docs/eden/specs/eva-trem-funis-release-20261107.json"],
  ["eva_trem_contas_pagar_20261107", "docs/eden/specs/eva-trem-contas-pagar-release-20261107.json"],
  ["eva_trem_canal_caido_20261110", "docs/eden/specs/eva-trem-canal-caido-release-20261110.json"],
  ["eva_trem_ajustes_20261109", "docs/eden/specs/eva-trem-ajustes-release-20261109.json"],
  ["eva_trem_od_overview_20261109", "docs/eden/specs/eva-trem-od-overview-release-20261109.json"],
  [
    "eva_trem_canal_od_sinais_20261112",
    "docs/eden/specs/eva-trem-canal-od-sinais-release-20261112.json",
  ],
  [
    "eva_trem_wa_fix_seguranca_2_20261112",
    "docs/eden/specs/eva-trem-wa-fix-seguranca-2-release-20261112.json",
  ],
  ["eva_trem_auditoria_20261107", "docs/eden/specs/eva-trem-auditoria-release-20261107.json"],
  [
    "eva_trem_google_business_20261108",
    "docs/eden/specs/eva-trem-google-business-release-20261108.json",
  ],
  ["eva_trem_vender_v1_20261111", "docs/eden/specs/eva-trem-vender-v1-release-20261111.json"],
  [
    "eva_trem_vender_v1_telas_20261111",
    "docs/eden/specs/eva-trem-vender-v1-telas-release-20261111.json",
  ],
  ["eva_trem_vender_v13_20261109", "docs/eden/specs/eva-trem-vender-v13-release-20261109.json"],
  ["eva_trem_vender_v12_20261109", "docs/eden/specs/eva-trem-vender-v12-release-20261109.json"],
  ["eva_trem_segmentos_20261109", "docs/eden/specs/eva-trem-segmentos-release-20261109.json"],
  [
    "eva_trem_campanhas_lotes_20261109",
    "docs/eden/specs/eva-trem-campanhas-lotes-release-20261109.json",
  ],
  [
    "eva_trem_autocadastro_mp_20261109",
    "docs/eden/specs/eva-trem-autocadastro-mp-release-20261109.json",
  ],
  ["eva_trem_aquecimento_20261109", "docs/eden/specs/eva-trem-aquecimento-release-20261109.json"],
  ["eva_trem_pente_fino_20261109", "docs/eden/specs/eva-trem-pente-fino-release-20261109.json"],
  ["eva_trem_publicos_20261110", "docs/eden/specs/eva-trem-publicos-release-20261110.json"],
  ["eva_trem_segunda_20261116", "docs/eden/specs/eva-trem-segunda-release-20261116.json"],
  ["eva_trem_vendas_mvp_20261116", "docs/eden/specs/eva-trem-vendas-mvp-release-20261116.json"],
  ["eva_trem_limpeza_20261116", "docs/eden/specs/eva-trem-limpeza-release-20261116.json"],
  ["eva_trem_escala_ops_20261114", "docs/eden/specs/eva-trem-escala-ops-release-20261114.json"],
  [
    "eva_trem_aquecimento_ajustes_20261109",
    "docs/eden/specs/eva-trem-aquecimento-ajustes-release-20261109.json",
  ],
  [
    "eva_trem_autocadastro_mp_wa_20261109",
    "docs/eden/specs/eva-trem-autocadastro-mp-wa-release-20261109.json",
  ],
  ["eva_trem_lote_a_20261109", "docs/eden/specs/eva-trem-lote-a-release-20261109.json"],
  ["eva_trem_lote_b_20261109", "docs/eden/specs/eva-trem-lote-b-release-20261109.json"],
  ["eva_trem_lote_d_20261109", "docs/eden/specs/eva-trem-lote-d-release-20261109.json"],
  [
    "eva_trem_autocadastro_otp_20261109",
    "docs/eden/specs/eva-trem-autocadastro-otp-release-20261109.json",
  ],
  [
    "eva_trem_aiqfome_contatos_20261109",
    "docs/eden/specs/eva-trem-aiqfome-contatos-release-20261109.json",
  ],
  [
    "eva_trem_academy_escopo_20261109",
    "docs/eden/specs/eva-trem-academy-escopo-release-20261109.json",
  ],
  [
    "eva_trem_academy_modulo_20261117",
    "docs/eden/specs/eva-trem-academy-modulo-release-20261117.json",
  ],
  [
    "eva_trem_abertura_2_bolhas_20261118",
    "docs/eden/specs/eva-trem-abertura-2-bolhas-release-20261118.json",
  ],
  ["eva_trem_aiqfome_base_20261116", "docs/eden/specs/eva-trem-aiqfome-base-release-20261116.json"],
  ["eva_trem_claim_nativo_20261109", "docs/eden/specs/eva-trem-claim-nativo-release-20261109.json"],
  [
    "eva_trem_voz_todos_chips_20261109",
    "docs/eden/specs/eva-trem-voz-todos-chips-release-20261109.json",
  ],
  [
    "eva_trem_cortesia_avulsa_20261109",
    "docs/eden/specs/eva-trem-cortesia-avulsa-release-20261109.json",
  ],
  [
    "eva_trem_clevel_vinculo_20261109",
    "docs/eden/specs/eva-trem-clevel-vinculo-release-20261109.json",
  ],
  ["eva_trem_pap_perfil_20261109", "docs/eden/specs/eva-trem-pap-perfil-release-20261109.json"],
  ["eva_trem_vender_v11_20261113", "docs/eden/specs/eva-trem-vender-v11-release-20261113.json"],
  ["eva_trem_nfse_direto_20261108", "docs/eden/specs/eva-trem-nfse-direto-release-20261108.json"],
  ["eva_trem_bancario_20261106", "docs/eden/specs/eva-trem-bancario-release-20261106.json"],
  ["eva_trem_gateways_20261106", "docs/eden/specs/eva-trem-gateways-release-20261106.json"],
  ["eva_trem_mobipedidos_20261106", "docs/eden/specs/eva-trem-mobipedidos-release-20261106.json"],
  ["eva_trem_gestor_api_20261107", "docs/eden/specs/eva-trem-gestor-api-release-20261107.json"],
  ["eva_trem_portal_rotas_20261030", "docs/eden/specs/eva-trem-portal-rotas-release-20261030.json"],
  ["eva_trem_lote_front_20261109", "docs/eden/specs/eva-trem-lote-front-release-20261109.json"],
  ["eva_trem_fix_logout_20261109", "docs/eden/specs/eva-trem-fix-logout-release-20261109.json"],
  ["eva_trem_23_20261026", "docs/eden/specs/eva-trem-23-release-20261026.json"],
  ["eva_trem_23b_20261026", "docs/eden/specs/eva-trem-23b-release-20261026.json"],
  ["eva_trem_6_20261024", "docs/eden/specs/eva-trem-6-release-20261024.json"],
  [
    "eva_trem_cardapio_cache_20261110",
    "docs/eden/specs/eva-trem-cardapio-cache-release-20261110.json",
  ],
  ["eva_trem_7_20261024", "docs/eden/specs/eva-trem-7-release-20261024.json"],
  ["eva_trem_14_20261026", "docs/eden/specs/eva-trem-14-release-20261026.json"],
]);

function reconcileDomainScope() {
  if (!RECONCILE_DOMAIN_SCOPE) return undefined;
  if (TREM_SPECS.has(RECONCILE_DOMAIN_SCOPE)) {
    const train = JSON.parse(sourceFile(TREM_SPECS.get(RECONCILE_DOMAIN_SCOPE))).domains?.[
      RECONCILE_DOMAIN_SCOPE
    ];
    if (
      !Array.isArray(train?.memberDomains) ||
      !train.memberDomains.length ||
      !Array.isArray(train.migrationsPrefix) ||
      !train.migrationsPrefix.length
    )
      fail("NO_GO_PR156_RECONCILE_DOMAIN_SCOPE_INVALID", RECONCILE_DOMAIN_SCOPE);
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_unico_20261028" &&
      (train.migrationsPrefix.length !== 9 || train.migrationsPrefix.includes("20261031120900"))
    )
      fail("NO_GO_PR156_RECONCILE_TREM_40_MIGRATION_SCOPE_INVALID");
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_41_20261028" &&
      (train.migrationsPrefix.length !== 4 ||
        train.migrationsPrefix.some((version) => !version.startsWith("2026103114")))
    )
      fail("NO_GO_PR156_RECONCILE_TREM_41_MIGRATION_SCOPE_INVALID");
    // Trem 42: forward migrations only inside 20261031150000-20261031150499 (#996 and the
    // 42-N fronts), so the list grows without touching this check.
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_42_20261028" &&
      (train.migrationsPrefix.length === 0 ||
        train.migrationsPrefix.some(
          (version) => version < "20261031150000" || version > "20261031150499",
        ))
    )
      fail("NO_GO_PR156_RECONCILE_TREM_42_MIGRATION_SCOPE_INVALID");
    // Trem 43: list starts empty; forward migrations only inside 20261031160000-20261031160499.
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_43_20261028" &&
      train.migrationsPrefix.some(
        (version) => version < "20261031160000" || version > "20261031160499",
      )
    )
      fail("NO_GO_PR156_RECONCILE_TREM_43_MIGRATION_SCOPE_INVALID");
    // Trem 44: list starts empty; forward migrations only inside 20261031170000-20261031219999.
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_44_20261028" &&
      train.migrationsPrefix.some(
        (version) => version < "20261031170000" || version > "20261031219999",
      )
    )
      fail("NO_GO_PR156_RECONCILE_TREM_44_MIGRATION_SCOPE_INVALID");
    // Trem 45: forward migrations only inside 20261031220000-20261031229999.
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_45_20261029" &&
      train.migrationsPrefix.some(
        (version) => version < "20261031220000" || version > "20261031229999",
      )
    )
      fail("NO_GO_PR156_RECONCILE_TREM_45_MIGRATION_SCOPE_INVALID");
    // Trem 47: forward migrations only inside 20261031230000-20261031239999.
    if (
      RECONCILE_DOMAIN_SCOPE === "eva_trem_47_20261029" &&
      train.migrationsPrefix.some(
        (version) => version < "20261031230000" || version > "20261031239999",
      )
    )
      fail("NO_GO_PR156_RECONCILE_TREM_47_MIGRATION_SCOPE_INVALID");
    // Trem 49 e 50: forward migrations only inside 20261031240000-20261031249999.
    if (
      (RECONCILE_DOMAIN_SCOPE === "eva_trem_49_20261029" ||
        RECONCILE_DOMAIN_SCOPE === "eva_trem_50_20261029") &&
      train.migrationsPrefix.some(
        (version) => version < "20261031240000" || version > "20261031249999",
      )
    )
      fail("NO_GO_PR156_RECONCILE_TREM_49_MIGRATION_SCOPE_INVALID");
    return {
      name: RECONCILE_DOMAIN_SCOPE,
      domains: train.memberDomains,
      versions: train.migrationsPrefix,
    };
  }
  const scope = RECONCILE_DOMAIN_SCOPES.get(RECONCILE_DOMAIN_SCOPE);
  if (!scope) fail("NO_GO_PR156_RECONCILE_DOMAIN_SCOPE_INVALID", RECONCILE_DOMAIN_SCOPE);
  return { name: RECONCILE_DOMAIN_SCOPE, domains: [scope[0]], versions: scope[1] };
}

// Repo version before the rename -> production version, for every pair whose
// repository file now carries the production version. The pairs come from the
// versioned map; this fails closed if the tree disagrees with it, so a stale
// alias or a half-applied rename can never be treated as the same migration.
function renamedToProductionVersions(migrationPaths) {
  let map;
  try {
    map = JSON.parse(sourceFile(VERSION_MAP));
  } catch {
    fail("NO_GO_PR156_RECONCILE_VERSION_MAP_INVALID");
  }
  if (map.schemaVersion !== 1 || !Array.isArray(map.pares) || map.pares.length !== 90)
    fail("NO_GO_PR156_RECONCILE_VERSION_MAP_INVALID");
  const present = new Set(migrationPaths.map((entry) => path.basename(entry).slice(0, 14)));
  const renamed = new Map();
  for (const pair of map.pares) {
    if (!/^\d{14}$/.test(pair.versaoProd) || !/^\d{14}$/.test(pair.versaoRepoAntes))
      fail("NO_GO_PR156_RECONCILE_VERSION_MAP_INVALID", pair.versaoProd || "missing");
    const expectedVersion = pair.status === "renomeado" ? pair.versaoProd : pair.versaoRepoAntes;
    const staleVersion = pair.status === "renomeado" ? pair.versaoRepoAntes : pair.versaoProd;
    if (!present.has(expectedVersion) || present.has(staleVersion))
      fail("NO_GO_PR156_RECONCILE_VERSION_MAP_TREE_MISMATCH", pair.versaoProd);
    if (pair.status === "renomeado") renamed.set(pair.versaoRepoAntes, pair.versaoProd);
  }
  if (renamed.size !== map.contagem?.renomeado)
    fail("NO_GO_PR156_RECONCILE_VERSION_MAP_COUNT_MISMATCH", String(renamed.size));
  return renamed;
}

function septemberRemoteAliasEvidence() {
  let evidence;
  try {
    evidence = JSON.parse(sourceFile(SEPTEMBER_REMOTE_ALIASES));
  } catch {
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_EVIDENCE_INVALID");
  }
  if (evidence.schemaVersion !== 1 || !Array.isArray(evidence.rows) || evidence.rows.length !== 13)
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_EVIDENCE_INVALID");
  return evidence;
}

function september21RemoteAliasEvidence(expectedSourceSha) {
  let evidence;
  try {
    evidence = JSON.parse(sourceFile(SEPTEMBER21_REMOTE_ALIASES));
  } catch {
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER21_ALIAS_EVIDENCE_INVALID");
  }
  if (
    evidence.schemaVersion !== 1 ||
    evidence.projectRef !== PR156_PROJECT_REF ||
    !/^[a-f0-9]{40}$/.test(evidence.sourceSha || "") ||
    !Array.isArray(evidence.rows) ||
    evidence.rows.length !== 1
  )
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER21_ALIAS_EVIDENCE_INVALID");
  try {
    execFileSync("git", ["merge-base", "--is-ancestor", evidence.sourceSha, expectedSourceSha], {
      cwd: ROOT,
      stdio: "ignore",
    });
  } catch {
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER21_ALIAS_EVIDENCE_PROVENANCE_DRIFT");
  }
  return evidence;
}

function fail(code, details = "") {
  throw new Error(`${code}${details ? `:${details}` : ""}`);
}

function git(args, options = {}) {
  try {
    return execFileSync("git", args, { cwd: ROOT, encoding: "utf8", ...options }).trim();
  } catch {
    fail("NO_GO_PR156_RECONCILE_GIT", args.join(" "));
  }
}

function sourceFile(relativePath) {
  try {
    return execFileSync("git", ["show", `${SOURCE_REF}:${relativePath}`], {
      cwd: ROOT,
      encoding: "utf8",
    });
  } catch {
    fail("NO_GO_PR156_RECONCILE_GIT_SOURCE", relativePath);
  }
}

function repositoryFile(relativePath) {
  try {
    return execFileSync("git", ["show", `HEAD:${relativePath}`], {
      cwd: ROOT,
      encoding: "utf8",
    });
  } catch {
    fail("NO_GO_PR156_RECONCILE_GIT_REPOSITORY_EVIDENCE", relativePath);
  }
}

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function mkdirEmpty(directory) {
  if (fs.existsSync(directory)) {
    if (!fs.statSync(directory).isDirectory() || fs.readdirSync(directory).length !== 0)
      fail("NO_GO_PR156_RECONCILE_WORKSPACE_NOT_EMPTY", directory);
  } else {
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
  }
}

function absoluteWorkspace(value) {
  if (!value || !path.isAbsolute(value)) fail("NO_GO_PR156_RECONCILE_WORKSPACE_ABSOLUTE_REQUIRED");
  const workspace = path.resolve(value);
  if (workspace === ROOT || ROOT.startsWith(`${workspace}${path.sep}`))
    fail("NO_GO_PR156_RECONCILE_WORKSPACE_MUST_NOT_CONTAIN_SOURCE", workspace);
  return workspace;
}

function parseArgs(argv) {
  const raw = argv.join(" ").toLowerCase();
  if (
    raw.includes("--include-all") ||
    raw.includes("repair") ||
    raw.includes("db push") ||
    raw.includes("migration up")
  )
    fail("NO_GO_PR156_RECONCILE_FORBIDDEN_OPERATION_REQUESTED");
  const [command, ...rest] = argv;
  const args = {};
  for (let index = 0; index < rest.length; index += 2) {
    const key = rest[index];
    const value = rest[index + 1];
    if (!key?.startsWith("--") || value === undefined) fail("NO_GO_PR156_RECONCILE_ARGUMENTS");
    args[key.slice(2)] = value;
  }
  if (
    !new Set(["prepare", "compose", "print-dry-run", "verify-dry-run", "verify-applied"]).has(
      command,
    )
  )
    fail("NO_GO_PR156_RECONCILE_COMMAND", command || "missing");
  if (!args.workspace) fail("NO_GO_PR156_RECONCILE_WORKSPACE_REQUIRED");
  if (command === "verify-dry-run" || command === "verify-applied") {
    if (Object.keys(args).length !== 2 || !args.output || !path.isAbsolute(args.output))
      fail("NO_GO_PR156_RECONCILE_DRY_RUN_OUTPUT_REQUIRED");
    return {
      command,
      workspace: absoluteWorkspace(args.workspace),
      output: path.resolve(args.output),
    };
  }
  if (Object.keys(args).length !== 1) fail("NO_GO_PR156_RECONCILE_ARGUMENTS");
  return { command, workspace: absoluteWorkspace(args.workspace) };
}

function sourceManifest() {
  const domainScope = reconcileDomainScope();
  const sourceSha = git(["rev-parse", SOURCE_REF]);
  const backend = JSON.parse(sourceFile(BACKEND_PACKAGE));
  const remote = JSON.parse(sourceFile(REMOTE_RECONCILIATION));
  const missing = JSON.parse(sourceFile(MISSING_SOURCE));
  // The 57-version common catalogue was introduced by this forward-fix, after
  // the squash target. Read it from the committed runner checkout, not its
  // working tree and not the older release tree.
  const common = JSON.parse(repositoryFile(REMOTE_COMMON));
  const audited = JSON.parse(sourceFile(AUDITED_STATEMENTS));
  const migrationPaths = git([
    "ls-tree",
    "-r",
    "--name-only",
    SOURCE_REF,
    "--",
    "supabase/migrations",
  ])
    .split("\n")
    .filter((entry) => /^supabase\/migrations\/\d{14}_.+\.sql$/.test(entry));
  const renamedToProduction = renamedToProductionVersions(migrationPaths);

  if (backend.productionMutationAuthorized !== false || backend.externalEffects !== false)
    fail("NO_GO_PR156_RECONCILE_BACKEND_POLICY_DRIFT");
  if (backend.applyPolicy?.includeAllMigrationPushForbidden !== true)
    fail("NO_GO_PR156_RECONCILE_INCLUDE_ALL_POLICY_DRIFT");
  if (
    remote.remoteHistory?.remoteOnlyVersionCount !== 148 ||
    remote.remoteHistory?.commonVersions !== 57
  )
    fail("NO_GO_PR156_RECONCILE_REMOTE_CATALOG_CARDINALITY_DRIFT");
  if (common.commonVersionCount !== 57 || common.commonVersions?.length !== 57)
    fail("NO_GO_PR156_RECONCILE_COMMON_CATALOG_CARDINALITY_DRIFT");
  if (missing.sourceEvidence?.versionsMissingFromAllLocalGitHistory !== 15)
    fail("NO_GO_PR156_RECONCILE_HISTORICAL_SOURCE_CARDINALITY_DRIFT");

  const allCandidates = [];
  for (const [domain, details] of Object.entries(backend.domains || {})) {
    for (const version of details.migrationsPrefix || []) {
      if (!/^\d{14}$/.test(version))
        fail("NO_GO_PR156_RECONCILE_INVALID_CANDIDATE_VERSION", `${domain}:${version}`);
      if (
        domain === "clevel_unified_shell" &&
        details.state === "PACKAGED_NOT_ACTIVATED" &&
        DEFERRED_UNACTIVATED_CANDIDATE_VERSIONS.has(version)
      )
        continue;
      if (FORBIDDEN_W0.has(version)) fail("NO_GO_PR156_RECONCILE_W0_CANDIDATE", version);
      const matches = migrationPaths.filter((candidate) =>
        path.basename(candidate).startsWith(`${version}_`),
      );
      if (matches.length !== 1)
        fail("NO_GO_PR156_RECONCILE_CANDIDATE_RESOLUTION", `${version}:matches=${matches.length}`);
      const file = matches[0];
      const content = sourceFile(file);
      allCandidates.push({ domain, version, file, sha256: sha256(content) });
    }
  }
  // Candidates are derived from the canonical backend package. This keeps the
  // reconciliation fail-closed for missing, duplicate, or forbidden versions
  // without requiring a code change whenever an authorized migration is added.
  if (!allCandidates.length) fail("NO_GO_PR156_RECONCILE_CANDIDATE_COUNT", "0");
  if (new Set(allCandidates.map((candidate) => candidate.version)).size !== allCandidates.length)
    fail("NO_GO_PR156_RECONCILE_DUPLICATE_CANDIDATE_VERSION");

  const candidateVersions = new Set(allCandidates.map((candidate) => candidate.version));
  const candidateByVersion = new Map(
    allCandidates.map((candidate) => [candidate.version, candidate]),
  );
  const remoteEquivalentVersions = [];
  for (const [
    candidateVersion,
    [remoteVersion, remoteName],
  ] of REMOTE_EQUIVALENT_CANDIDATE_VERSIONS) {
    if (!candidateVersions.has(candidateVersion))
      fail("NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_CANDIDATE_MISSING", candidateVersion);
    if (!/^\d{14}$/.test(remoteVersion) || !/^[a-z0-9_]+$/.test(remoteName))
      fail("NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_INVALID", candidateVersion);
    if (candidateVersions.has(remoteVersion))
      fail("NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_COLLIDES_WITH_CANDIDATE", remoteVersion);
    remoteEquivalentVersions.push(remoteVersion);
  }
  if (new Set(remoteEquivalentVersions).size !== remoteEquivalentVersions.length)
    fail("NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_DUPLICATE_VERSION");

  const septemberEvidence = septemberRemoteAliasEvidence();
  const september21Evidence = september21RemoteAliasEvidence(sourceSha);
  if (
    septemberEvidence.projectRef !== PR156_PROJECT_REF ||
    remote.projectRef !== PR156_PROJECT_REF ||
    !/^[a-f0-9]{40}$/.test(septemberEvidence.sourceSha || "")
  )
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_EVIDENCE_PROVENANCE_DRIFT");
  const septemberAliases = [...septemberEvidence.rows, ...september21Evidence.rows].filter(
    (alias) => !renamedToProduction.has(alias.candidateVersion),
  );
  const septemberRemoteVersions = [];
  for (const alias of septemberAliases) {
    const candidate = candidateByVersion.get(alias.candidateVersion);
    if (
      !candidate ||
      !/^\d{14}$/.test(alias.remoteVersion) ||
      !/^[a-z0-9_]+$/.test(alias.remoteName) ||
      !/^[a-f0-9]{64}$/.test(alias.localSha256) ||
      !/^[a-f0-9]{64}$/.test(alias.remoteFetchSha256) ||
      !new Set(["identical_sql", "comments_only", "historical_with_required_forward"]).has(
        alias.classification,
      ) ||
      candidate.sha256 !== alias.localSha256 ||
      candidateVersions.has(alias.remoteVersion) ||
      REMOTE_EQUIVALENT_CANDIDATE_VERSIONS.has(alias.candidateVersion)
    )
      fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_INVALID", alias.candidateVersion || "missing");
    if (alias.classification === "historical_with_required_forward") {
      const forward = candidateByVersion.get(alias.requiredForwardVersion);
      if (
        !/^\d{14}$/.test(alias.requiredForwardVersion || "") ||
        !/^[a-f0-9]{64}$/.test(alias.requiredForwardSha256 || "") ||
        !forward ||
        forward.sha256 !== alias.requiredForwardSha256 ||
        alias.requiredForwardVersion <= alias.candidateVersion ||
        alias.requiredForwardVersion <= alias.remoteVersion
      )
        fail("NO_GO_PR156_RECONCILE_SEPTEMBER_FORWARD_INVALID", alias.candidateVersion);
    } else if (alias.requiredForwardVersion || alias.requiredForwardSha256) {
      fail("NO_GO_PR156_RECONCILE_SEPTEMBER_FORWARD_UNEXPECTED", alias.candidateVersion);
    }
    septemberRemoteVersions.push(alias.remoteVersion);
  }
  if (
    new Set(septemberAliases.map((alias) => alias.candidateVersion)).size !==
    septemberAliases.length
  )
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_CANDIDATE_DUPLICATE");
  if (new Set(septemberRemoteVersions).size !== septemberRemoteVersions.length)
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_REMOTE_DUPLICATE");
  if (septemberRemoteVersions.some((version) => remoteEquivalentVersions.includes(version)))
    fail("NO_GO_PR156_RECONCILE_SEPTEMBER_ALIAS_LEGACY_REMOTE_COLLISION");

  const remoteOnlyVersions = remote.remoteHistory.remoteOnlyVersions;
  if (!Array.isArray(remoteOnlyVersions) || remoteOnlyVersions.length !== 148)
    fail("NO_GO_PR156_RECONCILE_REMOTE_ONLY_VERSION_LIST_DRIFT");
  const historical15 = missing.catalogEvidence?.rows || [];
  if (historical15.length !== 15) fail("NO_GO_PR156_RECONCILE_HISTORICAL15_LIST_DRIFT");
  if (!Array.isArray(audited.rows) || audited.rows.length !== 15)
    fail("NO_GO_PR156_RECONCILE_AUDITED_STATEMENTS_CARDINALITY_DRIFT");
  for (const row of historical15) {
    if (!remoteOnlyVersions.includes(row.version))
      fail("NO_GO_PR156_RECONCILE_HISTORICAL15_NOT_IN_REMOTE_SET", row.version);
    const statement = audited.rows.find((candidate) => candidate.version === row.version);
    if (
      !statement ||
      statement.name !== row.name ||
      statement.statementsSha256 !== row.statementsSha256 ||
      !Array.isArray(statement.statements) ||
      statement.statements.length !== 1 ||
      sha256(statement.statements[0]) !== row.statementsSha256
    )
      fail("NO_GO_PR156_RECONCILE_HISTORICAL15_STATEMENT_AUDIT_MISMATCH", row.version);
  }
  const auditedRemoteVersions = [
    ...new Set([...remoteOnlyVersions, ...common.commonVersions]),
  ].sort();
  if (auditedRemoteVersions.length !== 205)
    fail(
      "NO_GO_PR156_RECONCILE_FULL_REMOTE_CATALOG_CARDINALITY_DRIFT",
      String(auditedRemoteVersions.length),
    );
  const localVersions = new Set(
    migrationPaths.map((migrationPath) => path.basename(migrationPath).slice(0, 14)),
  );
  for (const version of common.commonVersions) {
    if (!localVersions.has(version))
      fail("NO_GO_PR156_RECONCILE_COMMON_VERSION_NOT_LOCAL", version);
  }
  if (sha256(`${auditedRemoteVersions.join("\n")}\n`) !== common.remoteMigrationVersionSetSha256)
    fail("NO_GO_PR156_RECONCILE_FULL_REMOTE_CATALOG_DIGEST_DRIFT");

  for (const [version, file] of DEFERRED_REMOTE_BACKFILL_CANDIDATES) {
    if (candidateByVersion.get(version)?.file !== file)
      fail("NO_GO_PR156_RECONCILE_DEFERRED_BACKFILL_CANDIDATE_DRIFT", version);
  }
  for (const version of VERIFIED_REMOTE_CANDIDATE_PREFIX) {
    if (!candidateByVersion.has(version))
      fail("NO_GO_PR156_RECONCILE_PARTIAL_PREFIX_CANDIDATE_MISSING", version);
    if (FORBIDDEN_W0.has(version)) fail("NO_GO_PR156_RECONCILE_PARTIAL_PREFIX_W0", version);
  }
  const candidates = (
    domainScope
      ? allCandidates.filter((candidate) => domainScope.domains.includes(candidate.domain))
      : allCandidates
  ).sort((a, b) => a.version.localeCompare(b.version));
  if (
    domainScope &&
    (candidates.length !== domainScope.versions.length ||
      candidates.some((candidate) => !domainScope.versions.includes(candidate.version)))
  )
    fail("NO_GO_PR156_RECONCILE_DOMAIN_SCOPE_CANDIDATE_MISMATCH", domainScope.name);

  const pendingCandidates = candidates
    .filter((candidate) => !VERIFIED_REMOTE_CANDIDATE_PREFIX.includes(candidate.version))
    .sort((a, b) => a.version.localeCompare(b.version));
  const verifiedRemoteCandidatesInScope = VERIFIED_REMOTE_CANDIDATE_PREFIX.filter((version) =>
    candidates.some((candidate) => candidate.version === version),
  );
  if (pendingCandidates.length !== candidates.length - verifiedRemoteCandidatesInScope.length)
    fail("NO_GO_PR156_RECONCILE_PARTIAL_PREFIX_PENDING_COUNT", String(pendingCandidates.length));
  const expectedRemoteVersions = [
    ...new Set([...auditedRemoteVersions, ...VERIFIED_REMOTE_CANDIDATE_PREFIX]),
  ].sort();
  if (expectedRemoteVersions.length !== 209)
    fail(
      "NO_GO_PR156_RECONCILE_PARTIAL_PREFIX_REMOTE_COUNT",
      String(expectedRemoteVersions.length),
    );

  return {
    schemaVersion: 2,
    purpose: "PR156 disposable remote-history reconciliation before linked dry-run",
    sourceRef: SOURCE_REF,
    sourceSha,
    projectRef: remote.projectRef,
    expectedAuditedRemoteMigrationCount: auditedRemoteVersions.length,
    expectedRemoteMigrationCount: expectedRemoteVersions.length,
    expectedRemoteVersions,
    verifiedRemoteCandidatePrefix: [...VERIFIED_REMOTE_CANDIDATE_PREFIX],
    expectedRemoteOnlyVersions: [...remoteOnlyVersions].sort(),
    expectedHistorical15: historical15.map(({ version, name, statementsSha256 }) => {
      const auditedStatement = audited.rows.find((entry) => entry.version === version);
      // `supabase migration fetch` does not write a raw `statements` array
      // element verbatim.  Its Go-compatible writer uses
      // `strings.Join(statements, ";\n") + ";\n"`, including the final
      // terminator even when the audited statement already ends in one.  Pin
      // that exact byte serialization separately from the immutable raw
      // statement hash so the historical name/version and SQL meaning remain
      // fail-closed.
      const fetchContents = `${auditedStatement.statements.join(";\n")};\n`;
      return {
        version,
        name,
        statementsSha256,
        fetchContentsSha256: sha256(fetchContents),
      };
    }),
    ...(domainScope ? { domainScope: domainScope.name } : {}),
    candidates,
    deferredRemoteBackfillCandidates: Object.fromEntries(DEFERRED_REMOTE_BACKFILL_CANDIDATES),
    remoteEquivalentCandidates: Object.fromEntries(REMOTE_EQUIVALENT_CANDIDATE_VERSIONS),
    septemberRemoteAliases: septemberAliases,
    pendingCandidates,
    forbiddenW0: [...FORBIDDEN_W0].sort(),
    forbiddenOperations: [
      "migration repair",
      "db push (non-dry-run)",
      "--include-all",
      "W0 reapplication",
    ],
  };
}

function writeJson(file, value) {
  fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
}

function readMarker(workspace) {
  const markerPath = path.join(workspace, WORKSPACE_MARKER);
  if (!fs.existsSync(markerPath)) fail("NO_GO_PR156_RECONCILE_WORKSPACE_MARKER_MISSING", workspace);
  const marker = JSON.parse(fs.readFileSync(markerPath, "utf8"));
  const domainScope = reconcileDomainScope();
  if (
    marker.schemaVersion !== 2 ||
    marker.purpose !== "PR156 disposable remote-history reconciliation before linked dry-run" ||
    marker.domainScope !== domainScope?.name
  )
    fail("NO_GO_PR156_RECONCILE_WORKSPACE_MARKER_INVALID");
  if (
    !Array.isArray(marker.candidates) ||
    !Array.isArray(marker.pendingCandidates) ||
    marker.expectedAuditedRemoteMigrationCount !== 205 ||
    marker.expectedRemoteMigrationCount !== 209 ||
    marker.expectedRemoteVersions?.length !== 209 ||
    JSON.stringify(marker.deferredRemoteBackfillCandidates) !==
      JSON.stringify(Object.fromEntries(DEFERRED_REMOTE_BACKFILL_CANDIDATES)) ||
    JSON.stringify(marker.remoteEquivalentCandidates) !==
      JSON.stringify(Object.fromEntries(REMOTE_EQUIVALENT_CANDIDATE_VERSIONS)) ||
    !Array.isArray(marker.septemberRemoteAliases) ||
    JSON.stringify(marker.verifiedRemoteCandidatePrefix) !==
      JSON.stringify(VERIFIED_REMOTE_CANDIDATE_PREFIX)
  )
    fail("NO_GO_PR156_RECONCILE_WORKSPACE_CARDINALITY_INVALID");
  const canonical = sourceManifest();
  if (
    marker.sourceSha !== canonical.sourceSha ||
    marker.domainScope !== canonical.domainScope ||
    JSON.stringify(marker.candidates) !== JSON.stringify(canonical.candidates) ||
    JSON.stringify(marker.pendingCandidates) !== JSON.stringify(canonical.pendingCandidates) ||
    JSON.stringify(marker.septemberRemoteAliases) !==
      JSON.stringify(canonical.septemberRemoteAliases)
  )
    fail("NO_GO_PR156_RECONCILE_WORKSPACE_CANONICAL_MANIFEST_MISMATCH");
  if (marker.sourceSha !== git(["rev-parse", marker.sourceRef]))
    fail("NO_GO_PR156_RECONCILE_SOURCE_REF_DRIFT", marker.sourceRef);
  return marker;
}

function migrationInventory(directory) {
  if (!fs.existsSync(directory))
    fail("NO_GO_PR156_RECONCILE_FETCHED_MIGRATIONS_MISSING", directory);
  const files = fs.readdirSync(directory).sort();
  // `supabase migration fetch` serializes a history row with an empty name as
  // `<version>_.sql`.  Keep accepting that exact CLI representation while
  // retaining the version, separator, and SQL-extension boundary.
  if (files.some((file) => !/^\d{14}_(?:.+)?\.sql$/.test(file)))
    fail("NO_GO_PR156_RECONCILE_FETCHED_MIGRATION_FILENAME_INVALID");
  const inventory = files.map((file) => {
    const version = file.slice(0, 14);
    const full = path.join(directory, file);
    if (!fs.statSync(full).isFile() || fs.readFileSync(full, "utf8").trim().length === 0)
      fail("NO_GO_PR156_RECONCILE_FETCHED_MIGRATION_EMPTY", file);
    return { file, version, full, sha256: sha256(fs.readFileSync(full)) };
  });
  if (new Set(inventory.map((entry) => entry.version)).size !== inventory.length)
    fail("NO_GO_PR156_RECONCILE_FETCHED_MIGRATION_VERSION_DUPLICATE");
  return inventory;
}

function prepare(workspace) {
  mkdirEmpty(workspace);
  const marker = sourceManifest();
  const fetchRoot = path.join(workspace, "remote-fetch", "supabase");
  fs.mkdirSync(path.join(fetchRoot, "migrations"), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(fetchRoot, "config.toml"), sourceFile("supabase/config.toml"), {
    encoding: "utf8",
    mode: 0o600,
  });
  writeJson(path.join(workspace, WORKSPACE_MARKER), marker);
  fs.writeFileSync(
    path.join(workspace, "NEXT_READ_ONLY_FETCH.txt"),
    [
      "This workspace is disposable and contains no credentials.",
      "Do not run Supabase CLI commands manually from this workspace.",
      "Use the governed release runner: it writes the audited project ref only",
      "as disposable local CLI metadata and never calls `supabase link`.",
      "No repair, --include-all, migration up, or non-dry-run db push is allowed.",
    ].join("\n") + "\n",
    { encoding: "utf8", mode: 0o600 },
  );
  console.log("PR156_EPHEMERAL_RECONCILIATION_PREPARED");
  console.log(`SOURCE_SHA=${marker.sourceSha}`);
  console.log(`REMOTE_HISTORY_EXPECTED=${marker.expectedRemoteMigrationCount}`);
  console.log(`PR156_CANDIDATES_TOTAL=${marker.candidates.length}`);
  console.log(
    `PR156_CANDIDATES_ALREADY_REMOTE=${
      marker.candidates.filter((candidate) =>
        marker.verifiedRemoteCandidatePrefix.includes(candidate.version),
      ).length
    }`,
  );
  console.log(`PR156_CANDIDATES_PENDING_EXACT=${marker.pendingCandidates.length}`);
  console.log("REMOTE_MUTATION=false");
}

function compose(workspace) {
  const marker = readMarker(workspace);
  const remoteMigrations = path.join(workspace, "remote-fetch", "supabase", "migrations");
  const remote = migrationInventory(remoteMigrations);
  if (remote.length < marker.expectedRemoteMigrationCount)
    fail(
      "NO_GO_PR156_RECONCILE_FETCHED_REMOTE_COUNT_BELOW_AUDITED_BASELINE",
      `${remote.length}:minimum=${marker.expectedRemoteMigrationCount}`,
    );
  const remoteByVersion = new Map(remote.map((entry) => [entry.version, entry]));
  const remoteVersions = new Set(remoteByVersion.keys());
  const expectedRemoteVersions = new Set(marker.expectedRemoteVersions);
  const missingRemote = [...expectedRemoteVersions].filter(
    (version) => !remoteVersions.has(version),
  );
  if (missingRemote.length)
    fail(
      "NO_GO_PR156_RECONCILE_REMOTE_CATALOG_AUDITED_SET_MISSING",
      `missing=${missingRemote.join(",")}`,
    );
  for (const historical of marker.expectedHistorical15) {
    const expectedFile = `${historical.version}_${historical.name}.sql`;
    const fetched = remote.find((entry) => entry.file === expectedFile);
    if (!fetched) fail("NO_GO_PR156_RECONCILE_HISTORICAL15_FILENAME_MISMATCH", expectedFile);
    if (fetched.sha256 !== historical.fetchContentsSha256)
      fail("NO_GO_PR156_RECONCILE_HISTORICAL15_STATEMENT_MISMATCH", historical.version);
  }
  const remoteEquivalent = (candidate) =>
    REMOTE_EQUIVALENT_CANDIDATE_VERSIONS.get(candidate.version);
  const septemberAliasByCandidate = new Map(
    marker.septemberRemoteAliases.map((alias) => [alias.candidateVersion, alias]),
  );
  const septemberAlias = (candidate) => septemberAliasByCandidate.get(candidate.version);
  const usedSeptemberRemoteAliases = new Set();
  const candidateAppliedRemotely = (candidate) => {
    if (remoteVersions.has(candidate.version)) return true;
    const alias = septemberAlias(candidate);
    if (alias) {
      if (candidate.sha256 !== alias.localSha256)
        fail("NO_GO_PR156_RECONCILE_REMOTE_ALIAS_SOURCE_MISMATCH", candidate.version);
      const fetched = remoteByVersion.get(alias.remoteVersion);
      if (!fetched) return false;
      const expectedFile = `${alias.remoteVersion}_${alias.remoteName}.sql`;
      if (fetched.file !== expectedFile)
        fail(
          "NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_FILENAME_MISMATCH",
          `${candidate.version}:expected=${expectedFile}:actual=${fetched.file}`,
        );
      if (fetched.sha256 !== alias.remoteFetchSha256)
        fail("NO_GO_PR156_RECONCILE_REMOTE_ALIAS_CONTENT_MISMATCH", candidate.version);
      usedSeptemberRemoteAliases.add(candidate.version);
      return true;
    }
    const equivalent = remoteEquivalent(candidate);
    if (!equivalent) return false;
    const [remoteVersion, remoteName] = equivalent;
    const fetched = remoteByVersion.get(remoteVersion);
    if (!fetched) return false;
    const expectedFile = `${remoteVersion}_${remoteName}.sql`;
    if (fetched.file !== expectedFile)
      fail(
        "NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_FILENAME_MISMATCH",
        `${candidate.version}:expected=${expectedFile}:actual=${fetched.file}`,
      );
    return true;
  };
  const remotelyAppliedCandidates = marker.candidates
    .filter(candidateAppliedRemotely)
    .sort((a, b) => a.version.localeCompare(b.version));
  const remoteTailVersion = remote.at(-1)?.version;
  if (!remoteTailVersion) fail("NO_GO_PR156_RECONCILE_FETCHED_REMOTE_EMPTY");
  const deferredRemoteBackfillCandidates = marker.candidates
    .filter(
      (candidate) =>
        !candidateAppliedRemotely(candidate) &&
        marker.deferredRemoteBackfillCandidates[candidate.version] === candidate.file &&
        (NEVER_APPLY_HISTORICAL_CANDIDATE_VERSIONS.has(candidate.version) ||
          candidate.version < remoteTailVersion),
    )
    .sort((a, b) => a.version.localeCompare(b.version));
  // A migration already present in production is historical state and is
  // copied from the fetched remote inventory verbatim. Only pending local
  // candidates are source-validated below, so no remote migration is ever
  // rewritten or reapplied by this reconciliation.
  const pendingCandidates = marker.candidates
    .filter(
      (candidate) =>
        !candidateAppliedRemotely(candidate) &&
        !deferredRemoteBackfillCandidates.some(
          (deferred) => deferred.version === candidate.version,
        ),
    )
    .sort((a, b) => a.version.localeCompare(b.version));
  for (const alias of marker.septemberRemoteAliases) {
    if (alias.classification !== "historical_with_required_forward") continue;
    // The full alias catalogue is source-validated above. During a scoped
    // compose, require a paired forward only for an alias candidate that this
    // invocation is actually permitted to apply.
    if (!marker.candidates.some((candidate) => candidate.version === alias.candidateVersion))
      continue;
    const forwardRemote = remoteByVersion.get(alias.requiredForwardVersion);
    const forwardPending = pendingCandidates.some(
      (candidate) => candidate.version === alias.requiredForwardVersion,
    );
    const forwardCandidate = marker.candidates.find(
      (candidate) => candidate.version === alias.requiredForwardVersion,
    );
    const forwardSource = forwardCandidate ? sourceFile(forwardCandidate.file) : undefined;
    const forwardFetchSerialization = forwardSource ? sha256(`${forwardSource};\n`) : undefined;
    // CLI-applied history stores BEGIN, the body and COMMIT as separate
    // statements. Fetch joins them with ";\n", removing only these two
    // wrapper gaps. Keep every byte inside the approved SQL body unchanged;
    // this is not SQL/whitespace normalization or acceptance by version alone.
    const forwardTransactionFetchSerialization =
      forwardSource?.startsWith("begin;\n\n") && forwardSource.endsWith("\n\ncommit;\n")
        ? sha256(
            forwardSource
              .replace(/^begin;\n\n/, "begin;\n")
              .replace(/\n\ncommit;\n$/, "\ncommit;\n"),
          )
        : undefined;
    if (
      (forwardRemote &&
        !new Set([
          alias.requiredForwardSha256,
          forwardFetchSerialization,
          forwardTransactionFetchSerialization,
        ]).has(forwardRemote.sha256)) ||
      (!forwardRemote && !forwardPending)
    )
      fail("NO_GO_PR156_RECONCILE_REMOTE_ALIAS_FORWARD_REQUIRED", alias.candidateVersion);
  }

  const composeRoot = path.join(workspace, "reconciled");
  mkdirEmpty(composeRoot);
  const targetMigrations = path.join(composeRoot, "supabase", "migrations");
  fs.mkdirSync(targetMigrations, { recursive: true, mode: 0o700 });
  fs.copyFileSync(
    path.join(workspace, "remote-fetch", "supabase", "config.toml"),
    path.join(composeRoot, "supabase", "config.toml"),
  );
  for (const entry of remote) fs.copyFileSync(entry.full, path.join(targetMigrations, entry.file));
  for (const candidate of pendingCandidates) {
    if (FORBIDDEN_W0.has(candidate.version))
      fail("NO_GO_PR156_RECONCILE_W0_COMPOSE_ATTEMPT", candidate.version);
    const content = sourceFile(candidate.file);
    if (sha256(content) !== candidate.sha256)
      fail("NO_GO_PR156_RECONCILE_CANDIDATE_SOURCE_DRIFT", candidate.file);
    fs.writeFileSync(path.join(targetMigrations, path.basename(candidate.file)), content, {
      encoding: "utf8",
      mode: 0o600,
    });
  }
  const composed = migrationInventory(targetMigrations);
  if (composed.length !== remote.length + pendingCandidates.length)
    fail("NO_GO_PR156_RECONCILE_COMPOSED_COUNT", String(composed.length));
  writeJson(path.join(composeRoot, "COMPOSED-MANIFEST.json"), {
    sourceSha: marker.sourceSha,
    ...(marker.domainScope ? { domainScope: marker.domainScope } : {}),
    remoteMigrationCount: remote.length,
    totalPr156CandidateCount: marker.candidates.length,
    alreadyRemotePr156CandidateVersions: remotelyAppliedCandidates.map(
      (candidate) => candidate.version,
    ),
    alreadyRemotePr156CandidateEquivalents: Object.fromEntries(
      remotelyAppliedCandidates
        .filter(
          (candidate) =>
            remoteEquivalent(candidate) ||
            (septemberAlias(candidate) && usedSeptemberRemoteAliases.has(candidate.version)),
        )
        .map((candidate) => [
          candidate.version,
          septemberAlias(candidate)?.remoteVersion || remoteEquivalent(candidate)[0],
        ]),
    ),
    deferredRemoteBackfillCandidateVersions: deferredRemoteBackfillCandidates.map(
      (candidate) => candidate.version,
    ),
    remoteTailVersion,
    pendingPr156CandidateCount: pendingCandidates.length,
    pendingCandidateVersions: pendingCandidates.map((candidate) => candidate.version),
    composedMigrationCount: composed.length,
    remoteInventorySha256: sha256(
      remote.map((entry) => `${entry.file}:${entry.sha256}`).join("\n"),
    ),
    productionMutation: false,
  });
  console.log("PR156_EPHEMERAL_RECONCILIATION_COMPOSED");
  console.log(`REMOTE_HISTORY_EXACT=${remote.length}`);
  console.log(`PR156_CANDIDATES_ALREADY_REMOTE=${remotelyAppliedCandidates.length}`);
  console.log(
    `PR156_CANDIDATES_DEFERRED_REMOTE_BACKFILL=${deferredRemoteBackfillCandidates.length}`,
  );
  console.log(`PR156_CANDIDATES_PENDING_EXACT=${pendingCandidates.length}`);
  console.log(`COMPOSED_MIGRATIONS=${composed.length}`);
  console.log("DB_PUSH_EXECUTED=false");
}

function printDryRun(workspace) {
  const marker = readMarker(workspace);
  const composed = path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json");
  if (!fs.existsSync(composed)) fail("NO_GO_PR156_RECONCILE_COMPOSED_MANIFEST_MISSING");
  const record = JSON.parse(fs.readFileSync(composed, "utf8"));
  const recordedCandidates = [
    ...(record.alreadyRemotePr156CandidateVersions || []),
    ...(record.deferredRemoteBackfillCandidateVersions || []),
    ...(record.pendingCandidateVersions || []),
  ].sort();
  const markerCandidates = marker.candidates.map((candidate) => candidate.version).sort();
  if (
    record.domainScope !== marker.domainScope ||
    record.totalPr156CandidateCount !== marker.candidates.length ||
    record.pendingPr156CandidateCount !== record.pendingCandidateVersions.length ||
    new Set(recordedCandidates).size !== recordedCandidates.length ||
    JSON.stringify(recordedCandidates) !== JSON.stringify(markerCandidates) ||
    record.remoteMigrationCount < 209 ||
    record.composedMigrationCount !==
      record.remoteMigrationCount + record.pendingPr156CandidateCount
  )
    fail("NO_GO_PR156_RECONCILE_COMPOSED_MANIFEST_INVALID");
  console.log("PR156_EPHEMERAL_RECONCILIATION_READY_FOR_LINKED_DRY_RUN");
  console.log(`cd ${path.join(workspace, "reconciled")}`);
  console.log("Governed runner seeds the exact audited project ref in disposable CLI metadata.");
  console.log("supabase migration list --linked");
  console.log("supabase db push --linked --dry-run");
  console.log("STOP_AFTER_DRY_RUN=true");
  console.log("NON_DRY_RUN_DB_PUSH_FORBIDDEN=true");
}

function stripAnsiSgrOnly(text, phase) {
  // Supabase CLI decorates migration filenames with Select Graphic Rendition
  // (SGR) color sequences when its output is captured from GitHub Actions.
  // Normalize only that presentation layer. Any other ESC sequence remains a
  // fail-closed condition rather than becoming invisible to the verifier.
  const normalized = text.replace(/\u001B\[[0-9;]*m/g, "");
  if (normalized.includes("\u001B"))
    fail(`NO_GO_PR156_RECONCILE_${phase}_UNSUPPORTED_ANSI_ESCAPE_SEQUENCE`);
  return normalized;
}

function pendingVersionsFromDryRun(text) {
  // Recent Supabase CLI releases print the pending migration set as a bounded
  // list instead of one "Applying migration" line per item.  A version-looking
  // token elsewhere in the command output is not evidence of a pending
  // migration, so when that native section is present it is its sole source of
  // truth.  `Finished` is required as the end marker: an interrupted or
  // truncated command must never certify a complete set merely because it
  // printed every expected bullet before failing.
  const lines = text.split(/\r?\n/);
  const sectionStart = lines.findIndex((line) =>
    /^\s*Would push these migrations:\s*$/i.test(line),
  );
  if (sectionStart !== -1) {
    const sectionEnd = lines.findIndex(
      (line, index) => index > sectionStart && /^\s*Finished\b/i.test(line),
    );
    if (sectionEnd === -1) fail("NO_GO_PR156_RECONCILE_DRY_RUN_SECTION_UNTERMINATED");
    return lines
      .slice(sectionStart + 1, sectionEnd)
      .flatMap((line) => {
        const match = /^\s*•\s+(\d{14})_[^\s\\/]+\.sql\s*$/.exec(line);
        return match ? [match[1]] : [];
      })
      .sort();
  }

  // Keep recognizing the older CLI's line-oriented output for existing
  // governed receipts.  This fallback is intentionally unavailable once the
  // bounded native section has appeared above.
  const pattern =
    /(?:dry[ -]?run[^\n]*?(?:would\s+)?apply(?:ing)?\s+(?:migration\s+)?|would\s+apply\s+(?:migration\s+)?|applying\s+(?:migration\s+)?)`?(\d{14})`?/gi;
  return [...text.matchAll(pattern)].map((match) => match[1]).sort();
}

function hasRemoteUpToDateConfirmation(text) {
  return /^\s*Remote database is up to date\.\s*$/im.test(text);
}

function verifyDryRun(workspace, output) {
  const marker = readMarker(workspace);
  const composed = path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json");
  if (!fs.existsSync(composed)) fail("NO_GO_PR156_RECONCILE_COMPOSED_MANIFEST_MISSING");
  if (!fs.existsSync(output) || !fs.statSync(output).isFile())
    fail("NO_GO_PR156_RECONCILE_DRY_RUN_OUTPUT_MISSING", output);
  const capturedText = fs.readFileSync(output, "utf8");
  const text = stripAnsiSgrOnly(capturedText, "DRY_RUN");
  if (/migration repair|--include-all|db push[^\n]*--include-all/i.test(text))
    fail("NO_GO_PR156_RECONCILE_DRY_RUN_FORBIDDEN_TOKEN");
  const pending = pendingVersionsFromDryRun(text);
  const record = JSON.parse(fs.readFileSync(composed, "utf8"));
  if (record.domainScope !== marker.domainScope)
    fail("NO_GO_PR156_RECONCILE_COMPOSED_MANIFEST_SCOPE_MISMATCH");
  const allowed = [...record.pendingCandidateVersions].sort();
  if (!pending.length && (allowed.length !== 0 || !hasRemoteUpToDateConfirmation(text)))
    fail("NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_VERSIONS_UNPARSEABLE");
  const pendingSet = new Set(pending);
  const allowedSet = new Set(allowed);
  if (pending.length !== pendingSet.size)
    fail("NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_VERSION_DUPLICATE");
  const missing = allowed.filter((version) => !pendingSet.has(version));
  const unexpected = pending.filter((version) => !allowedSet.has(version));
  if (missing.length || unexpected.length)
    fail(
      "NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH",
      `missing=${missing.join(",") || "none"};unexpected=${unexpected.join(",") || "none"}`,
    );
  writeJson(path.join(workspace, "reconciled", "DRY-RUN-VERIFIED.json"), {
    sourceSha: marker.sourceSha,
    ...(marker.domainScope ? { domainScope: marker.domainScope } : {}),
    pendingPr156CandidateCount: pending.length,
    pendingVersions: pending,
    alreadyRemotePr156CandidateVersions: record.alreadyRemotePr156CandidateVersions,
    capturedOutputSha256: sha256(capturedText),
    productionMutation: false,
  });
  console.log("PR156_LINKED_DRY_RUN_PENDING_SET_VERIFIED");
  console.log(`PENDING_PR156_CANDIDATES_EXACT=${pending.length}`);
  console.log("DB_PUSH_EXECUTED=false");
}

function verifyApplied(workspace, output) {
  readMarker(workspace);
  const composed = path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json");
  if (!fs.existsSync(composed)) fail("NO_GO_PR156_RECONCILE_COMPOSED_MANIFEST_MISSING");
  if (!fs.existsSync(output) || !fs.statSync(output).isFile())
    fail("NO_GO_PR156_RECONCILE_POST_APPLY_DRY_RUN_OUTPUT_MISSING", output);
  const capturedText = fs.readFileSync(output, "utf8");
  const text = stripAnsiSgrOnly(capturedText, "POST_APPLY");
  if (/migration repair|--include-all|db push[^\n]*--include-all/i.test(text))
    fail("NO_GO_PR156_RECONCILE_POST_APPLY_FORBIDDEN_TOKEN");
  const pending = pendingVersionsFromDryRun(text);
  if (pending.length)
    fail("NO_GO_PR156_RECONCILE_POST_APPLY_PENDING_MIGRATIONS", pending.join(","));
  if (!hasRemoteUpToDateConfirmation(text))
    fail("NO_GO_PR156_RECONCILE_POST_APPLY_UP_TO_DATE_CONFIRMATION_MISSING");
  writeJson(path.join(workspace, "reconciled", "POST-APPLY-VERIFIED.json"), {
    sourceSha: JSON.parse(fs.readFileSync(composed, "utf8")).sourceSha,
    postApplyDryRunOutputSha256: sha256(capturedText),
    pendingPr156CandidateCount: 0,
    productionMutation: true,
  });
  console.log("PR156_LINKED_POST_APPLY_ZERO_PENDING_VERIFIED");
}

try {
  const { command, workspace, output } = parseArgs(process.argv.slice(2));
  if (command === "prepare") prepare(workspace);
  if (command === "compose") compose(workspace);
  if (command === "print-dry-run") printDryRun(workspace);
  if (command === "verify-dry-run") verifyDryRun(workspace, output);
  if (command === "verify-applied") verifyApplied(workspace, output);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 2;
}
