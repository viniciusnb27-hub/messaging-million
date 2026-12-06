// Gerado a partir dos tipos do banco de produção (Supabase generate_typescript_types, schema public).
// Só as RPCs que o frontend (src/) chama. Para atualizar: gere de novo os tipos, rode o script de
// extração e substitua este arquivo. Não edite à mão. Uso: `rpc()` em ./rpc.ts.
import type { Database, Json } from "./types";

export type EvaRpcCatalog = {
  claim_crm_lead_from_queue: {
    Args: { p_lead_id: string };
    Returns: {
      assigned_seller_id: string | null;
      claimed_at: string | null;
      claimed_from_queue_id: string | null;
      commercial_attribution: string | null;
      company_ref_id: string | null;
      contact_name: string;
      contact_number: string | null;
      conversation_id: string | null;
      created_at: string;
      empresa_id: string;
      erp_delivery_metadata: Json;
      erp_last_error: string | null;
      erp_sync_status: string;
      human_owner_since: string | null;
      human_owner_user_id: string | null;
      id: string;
      lead_queue_id: string | null;
      lifecycle_status: string;
      loss_reason_code: string | null;
      next_action_at: string | null;
      notes: string;
      operational_owner: string | null;
      pipeline_id: string;
      position: number;
      primary_email: string | null;
      routed_product_id: string | null;
      routing_due_at: string | null;
      routing_source: string | null;
      routing_status: string;
      sale_actor: string | null;
      sales_ready_at: string | null;
      seller_accepted_at: string | null;
      seller_assigned_at: string | null;
      seller_credit_locked_at: string | null;
      seller_first_action_at: string | null;
      seller_ownership_expires_at: string | null;
      source_campaign_id: string | null;
      stage_entered_at: string | null;
      stage_id: string;
      updated_at: string;
      value: number | null;
    };
    SetofOptions: {
      from: "*";
      to: "crm_leads";
      isOneToOne: true;
      isSetofReturn: false;
    };
  };
  control_blast_campaign: {
    Args: { p_action: string; p_campaign_id: string };
    Returns: {
      agent_id: string;
      approval_requested_at: string | null;
      approval_status: string;
      approved_at: string | null;
      approved_by: string | null;
      archive_reason: string | null;
      archived_at: string | null;
      archived_by: string | null;
      attribution_stage_id: string | null;
      batch_size: number;
      channel: string;
      completed_at: string | null;
      created_at: string;
      device_id: string | null;
      dispatch_lane: string;
      empresa_id: string;
      error_count: number;
      error_message: string | null;
      estimated_conversion_rate: number | null;
      estimated_duration_seconds: number | null;
      estimated_response_rate: number | null;
      id: string;
      interval_seconds: number;
      lgpd_contact_origin_note: string | null;
      lgpd_declared_at: string | null;
      lgpd_declared_by: string | null;
      lgpd_legal_basis: string | null;
      name: string;
      offered_product: string | null;
      pause_code: string | null;
      product_key: string;
      queue_kernel_enabled: boolean;
      scheduled_at: string | null;
      segment_id: string | null;
      send_timezone: string;
      send_weekdays: number[];
      send_window_end: string;
      send_window_start: string;
      sent_count: number;
      snapshot_id: string | null;
      source_query: Json;
      source_snapshot: Json;
      source_type: string;
      started_at: string | null;
      status: Database["public"]["Enums"]["campaign_status"];
      total_contacts: number;
      user_id: string;
      warmup_daily_cap: number;
      warmup_enabled: boolean;
      warmup_maturation_hours: number;
      warmup_max_interval_seconds: number;
      warmup_min_interval_seconds: number;
      warmup_mode: string;
    };
    SetofOptions: {
      from: "*";
      to: "blast_campaigns";
      isOneToOne: true;
      isSetofReturn: false;
    };
  };
  crm_find_lead_duplicates: {
    Args: { p_lead_id: string };
    Returns: {
      contact_name: string;
      contact_number: string;
      lead_id: string;
      matched_on: string[];
      primary_email: string;
    }[];
  };
  crm_get_lead_business_unit_options: {
    Args: never;
    Returns: {
      empresa_id: string;
      id: string;
      name: string;
    }[];
  };
  crm_get_lead_identities: {
    Args: { p_lead_id: string };
    Returns: {
      canonical_value: string;
      display_value: string;
      first_seen_at: string;
      id: string;
      kind: string;
      last_seen_at: string;
      verified_at: string;
    }[];
  };
  crm_get_lead_timeline: {
    Args: { p_lead_id: string; p_limit?: number };
    Returns: {
      action: string;
      actor_user_id: string;
      created_at: string;
      id: string;
      metadata: Json;
      source: string;
    }[];
  };
  crm_search_leads_filtered: {
    Args: {
      p_after_created_at?: string;
      p_after_id?: string;
      p_attendant_type?: string;
      p_business_unit_ids?: string[];
      p_lifecycle_status?: string;
      p_limit?: number;
      p_origin_source?: string;
      p_pipeline_id?: string;
      p_portfolio_status?: string;
      p_routed_product_ids?: string[];
      p_search?: string;
      p_seller_id?: string;
      p_stage_id?: string;
    };
    Returns: {
      assigned_seller_id: string | null;
      claimed_at: string | null;
      claimed_from_queue_id: string | null;
      commercial_attribution: string | null;
      company_ref_id: string | null;
      contact_name: string;
      contact_number: string | null;
      conversation_id: string | null;
      created_at: string;
      empresa_id: string;
      erp_delivery_metadata: Json;
      erp_last_error: string | null;
      erp_sync_status: string;
      human_owner_since: string | null;
      human_owner_user_id: string | null;
      id: string;
      lead_queue_id: string | null;
      lifecycle_status: string;
      loss_reason_code: string | null;
      next_action_at: string | null;
      notes: string;
      operational_owner: string | null;
      pipeline_id: string;
      position: number;
      primary_email: string | null;
      routed_product_id: string | null;
      routing_due_at: string | null;
      routing_source: string | null;
      routing_status: string;
      sale_actor: string | null;
      sales_ready_at: string | null;
      seller_accepted_at: string | null;
      seller_assigned_at: string | null;
      seller_credit_locked_at: string | null;
      seller_first_action_at: string | null;
      seller_ownership_expires_at: string | null;
      source_campaign_id: string | null;
      stage_entered_at: string | null;
      stage_id: string;
      updated_at: string;
      value: number | null;
    }[];
    SetofOptions: {
      from: "*";
      to: "crm_leads";
      isOneToOne: false;
      isSetofReturn: true;
    };
  };
  ensure_lead_tasks: { Args: { _lead_id: string }; Returns: undefined };
  eva_academy_complete_lesson: {
    Args: {
      p_enrollment_id: string;
      p_evidence: Json;
      p_idempotency_key: string;
      p_lesson_id: string;
      p_score_bps: number;
    };
    Returns: Json;
  };
  eva_academy_content_review: {
    Args: {
      p_decision: string;
      p_idempotency_key: string;
      p_reason: string;
      p_revision_id: string;
    };
    Returns: Json;
  };
  eva_academy_course_propose: {
    Args: {
      p_business_unit_id: string;
      p_course_id: string;
      p_course_key: string;
      p_description: string;
      p_empresa_id: string;
      p_grants_capability: string;
      p_idempotency_key: string;
      p_pass_score_bps: number;
      p_product_id: string;
      p_title: string;
    };
    Returns: Json;
  };
  eva_academy_enroll: {
    Args: {
      p_course_id: string;
      p_idempotency_key: string;
      p_user_id: string;
    };
    Returns: Json;
  };
  eva_academy_issue_certification: {
    Args: { p_enrollment_id: string; p_idempotency_key: string };
    Returns: Json;
  };
  eva_academy_lesson_propose: {
    Args: {
      p_content: Json;
      p_idempotency_key: string;
      p_lesson_id: string;
      p_lesson_key: string;
      p_lesson_type: string;
      p_module_id: string;
      p_required: boolean;
      p_sequence: number;
      p_title: string;
    };
    Returns: Json;
  };
  eva_academy_module_propose: {
    Args: {
      p_course_id: string;
      p_description: string;
      p_idempotency_key: string;
      p_module_id: string;
      p_module_key: string;
      p_sequence: number;
      p_title: string;
    };
    Returns: Json;
  };
  eva_academy_snapshot: { Args: { p_empresa_id: string }; Returns: Json };
  eva_academy_team_progress: {
    Args: { p_empresa_id: string };
    Returns: {
      approved: boolean;
      certified_at: string;
      current_level: number;
      enrolled: boolean;
      last_activity_at: string;
      lessons_completed: number;
      modules_completed: number;
      modules_total: number;
      score_total: number;
      seller_name: string;
      seller_user_id: string;
      trilha: string;
    }[];
  };
  eva_acquisition_connections: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_acquisition_stalled_leads: {
    Args: { p_empresa_id: string; p_from?: string; p_to?: string };
    Returns: {
      campaign: string;
      channel: string;
      conversation_id: string;
      lead_id: string;
      minutes_waiting: number;
      reason_code: string;
      reason_label: string;
      received_at: string;
      source_key: string;
      touch_id: string;
    }[];
  };
  eva_admin_set_feature_flag: {
    Args: {
      p_allowed_business_unit_ids?: string[];
      p_allowed_position_keys?: string[];
      p_allowed_user_ids?: string[];
      p_empresa_id: string;
      p_enabled: boolean;
      p_flag_key: string;
      p_reason?: string;
    };
    Returns: Json;
  };
  eva_ads_credential_remove: {
    Args: { p_empresa_id: string; p_reason: string; p_secret_name: string };
    Returns: Json;
  };
  eva_ads_credential_save: {
    Args: {
      p_empresa_id: string;
      p_reason: string;
      p_secret_name: string;
      p_value: string;
    };
    Returns: Json;
  };
  eva_ads_integration_set_flag: {
    Args: {
      p_empresa_id: string;
      p_enabled: boolean;
      p_flag_key: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_ads_integrations_status: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_agent_factory_snapshot: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_agent_power_last: { Args: { p_empresa: string }; Returns: Json };
  eva_agent_prompt_restore: {
    Args: { p_agent: string; p_empresa: string; p_version: number };
    Returns: Json;
  };
  eva_agent_prompt_snapshot: {
    Args: {
      p_agent: string;
      p_empresa: string;
      p_note?: string;
      p_previous?: string;
      p_prompt: string;
    };
    Returns: Json;
  };
  eva_agent_set_power: {
    Args: { p_agent: string; p_empresa: string; p_on: boolean };
    Returns: Json;
  };
  eva_agent_version_create: {
    Args: {
      p_agent_key: string;
      p_allowed_tools: string[];
      p_config: Json;
      p_customer_facing: boolean;
      p_empresa_id: string;
      p_model_key: string;
      p_name: string;
      p_product_id: string;
      p_prompt_hash: string;
      p_prompt_source_ref: string;
      p_required_capabilities: string[];
    };
    Returns: Json;
  };
  eva_agent_version_transition: {
    Args: {
      p_agent_version_id: string;
      p_reason: string;
      p_target_status: string;
    };
    Returns: Json;
  };
  eva_agent_versions: {
    Args: { p_agent: string; p_empresa: string };
    Returns: Json;
  };
  eva_agentes_unificados_overview: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_bi_product_monthly_refresh: {
    Args: { p_month: string };
    Returns: Json;
  };
  eva_billing_account_upsert: {
    Args: {
      p_account_id: string;
      p_empresa_id: string;
      p_payload: Json;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_billing_dunning_rules_get: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_billing_dunning_rules_set: {
    Args: {
      p_empresa: string;
      p_suspend_after_days?: number;
      p_warn_days_before?: number;
    };
    Returns: Json;
  };
  eva_billing_template_get: {
    Args: { p_empresa: string; p_key: string };
    Returns: Json;
  };
  eva_billing_template_upsert: {
    Args: { p_body: string; p_empresa: string; p_key: string };
    Returns: Json;
  };
  eva_blacklist_add: {
    Args: {
      p_empresa: string;
      p_phone: string;
      p_product?: string;
      p_reason?: string;
    };
    Returns: Json;
  };
  eva_blacklist_check: {
    Args: { p_empresa: string; p_phone: string };
    Returns: Json;
  };
  eva_blacklist_list: {
    Args: {
      p_empresa: string;
      p_limit?: number;
      p_product?: string;
      p_search?: string;
    };
    Returns: Json;
  };
  eva_blacklist_remove: {
    Args: { p_empresa: string; p_id: string; p_reason: string };
    Returns: Json;
  };
  eva_blast_campaign_metrics: {
    Args: { p_campaign_ids: string[] };
    Returns: {
      campaign_id: string;
      closed_customers: number;
      replies: number;
      sent: number;
    }[];
  };
  eva_blast_receipts_read: {
    Args: { p_campaign_id: string; p_contact_ids: string[] };
    Returns: Json;
  };
  eva_budget_vs_actual: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month: string;
    };
    Returns: Json;
  };
  eva_business_units_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_c_level_scheduler_robots: { Args: never; Returns: Json };
  eva_c_level_system_failures: { Args: never; Returns: Json };
  eva_c_level_system_health: { Args: never; Returns: Json };
  eva_torre_controle_status: { Args: never; Returns: Json };
  eva_channel_health_status: { Args: never; Returns: Json };
  eva_campaign_archive: {
    Args: { p_campaign_id: string; p_kind: string; p_reason: string };
    Returns: Json;
  };
  eva_campaign_audience_import_guard: {
    Args: { p_campaign_id: string };
    Returns: Json;
  };
  eva_campaign_audience_summary: {
    Args: { p_campaign_id: string };
    Returns: Json;
  };
  eva_campaign_import_leads_batch: {
    Args: {
      p_batch_key: string;
      p_campaign_id: string;
      p_filters: Json;
      p_rows: Json;
    };
    Returns: Json;
  };
  eva_campaign_launch: {
    Args: {
      p_campaign_id: string;
      p_expected_optouts: number;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_campaign_launch_preview: {
    Args: { p_campaign_id: string };
    Returns: Json;
  };
  eva_campaign_live: { Args: { p_campaign_id: string }; Returns: Json };
  eva_campanhas_lotes_fill_done: { Args: { p_campaign_id: string }; Returns: Json };
  eva_campanhas_lotes_overview: { Args: { p_empresa_id: string }; Returns: Json };
  eva_campanhas_lotes_control: {
    Args: {
      p_empresa_id: string;
      p_uf: string;
      p_cidade: string;
      p_segmento: string;
      p_action: string;
    };
    Returns: Json;
  };
  eva_campaign_segment_control: {
    Args: { p_campaign_id: string; p_segmento: string; p_action: string };
    Returns: Json;
  };
  eva_campaign_set_pace: {
    Args: {
      p_campaign_id: string;
      p_interval_seconds: number;
      p_reason: string;
      p_weekdays: number[];
      p_window_end: string;
      p_window_start: string;
    };
    Returns: Json;
  };
  eva_cash_forecast: {
    Args: {
      p_business_unit_id?: string;
      p_days?: number;
      p_empresa_id: string;
    };
    Returns: Json;
  };
  eva_chip_pool_configure: {
    Args: { p_empresa_id: string; p_reason: string; p_settings: Json };
    Returns: Json;
  };
  eva_chip_pool_overview: { Args: { p_empresa_id: string }; Returns: Json };
  eva_chip_pool_set_stage: {
    Args: {
      p_daily_limit_override: number;
      p_device_id: string;
      p_empresa_id: string;
      p_reason: string;
      p_stage: string;
    };
    Returns: Json;
  };
  eva_chip_router_configure: {
    Args: {
      p_continuity_message: string;
      p_default_agent_id: string;
      p_empresa_id: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_chip_router_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_clevel_alert_config: { Args: never; Returns: Json };
  eva_clevel_alert_recipient_remove: {
    Args: { p_id: string };
    Returns: Json;
  };
  eva_clevel_alert_recipient_save: {
    Args: {
      p_active?: boolean;
      p_id: string;
      p_label: string;
      p_phone: string;
    };
    Returns: Json;
  };
  eva_clevel_alert_settings_save:
    | {
        Args: {
          p_cooldown_minutes: number;
          p_device_id: string;
          p_empresa: string;
          p_window_end: string;
          p_window_start: string;
        };
        Returns: Json;
      }
    | {
        Args: {
          p_cooldown_minutes: number;
          p_device_id: string;
          p_window_end: string;
          p_window_start: string;
        };
        Returns: Json;
      };
  eva_clevel_bi_by_customer: {
    Args: {
      p_month_end?: string;
      p_month_start: string;
      p_product_code?: string;
    };
    Returns: Json;
  };
  eva_clevel_bi_by_product: {
    Args: { p_month_end?: string; p_month_start: string };
    Returns: Json;
  };
  eva_clevel_dispatch_queue_set: {
    Args: { p_active: boolean; p_empresa: string; p_reason?: string };
    Returns: Json;
  };
  eva_clevel_dispatch_queue_status: { Args: never; Returns: Json };
  eva_client_health_snapshot: {
    Args: {
      p_beneficiary_client_id?: string;
      p_empresa_id: string;
      p_product_id: string;
    };
    Returns: Json;
  };
  eva_client_payment_snapshot: {
    Args: { p_empresa_id: string; p_product_id: string };
    Returns: Json;
  };
  eva_client_status: {
    Args: { p_client_ids?: string[]; p_empresa: string };
    Returns: {
      client_id: string;
      detail: Json;
      status: string;
      status_since: string;
    }[];
  };
  eva_clinic_admin_snapshot: {
    Args: { p_empresa_id: string; p_product_code?: string };
    Returns: Json;
  };
  eva_clinic_appointment_request: {
    Args: {
      p_beneficiary_client_id: string;
      p_date: string;
      p_doctor?: string;
      p_empresa_id: string;
      p_idempotency_key?: string;
      p_product_id: string;
      p_specialty: string;
      p_time: string;
    };
    Returns: Json;
  };
  eva_clinic_auth_reconcile_confirm: {
    Args: {
      p_client_id: string;
      p_empresa_id: string;
      p_expected_fingerprint: string;
      p_idempotency_key: string;
      p_reason: string;
      p_user_id: string;
    };
    Returns: Json;
  };
  eva_clinic_auth_reconcile_preview: {
    Args: { p_cpf: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_clinic_courtesy_client: {
    Args: { p_client_id: string; p_empresa: string };
    Returns: Json;
  };
  eva_clinic_courtesy_close: {
    Args: {
      p_courtesy_id: string;
      p_empresa: string;
      p_outcome?: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_courtesy_convert: {
    Args: { p_courtesy_id: string; p_empresa: string; p_reason: string };
    Returns: Json;
  };
  eva_clinic_courtesy_extend: {
    Args: {
      p_courtesy_id: string;
      p_days: number;
      p_empresa: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_courtesy_imported: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_clinic_courtesy_list: {
    Args: { p_client_ids?: string[]; p_empresa: string };
    Returns: Json;
  };
  eva_clinic_courtesy_mark_test: {
    Args: {
      p_courtesy_id: string;
      p_empresa: string;
      p_is_test: boolean;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_courtesy_paid_externally_set: {
    Args: {
      p_client_id: string;
      p_empresa: string;
      p_enabled: boolean;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_courtesy_set: {
    Args: {
      p_client_ids: string[];
      p_days?: number;
      p_empresa: string;
      p_enabled: boolean;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_degustacao_settings: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_clinic_degustacao_settings_set: {
    Args: {
      p_days: number;
      p_empresa: string;
      p_kind: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_entitlement_upsert: {
    Args: {
      p_client_id: string;
      p_empresa_id: string;
      p_entitlement_type: string;
      p_id?: string;
      p_metadata?: Json;
      p_product_id: string;
      p_remaining_uses?: number;
      p_source_ref?: string;
      p_status?: string;
      p_valid_until?: string;
    };
    Returns: Json;
  };
  eva_clinic_lsx_cadastro_phone: {
    Args: { p_lead_id: string };
    Returns: Json;
  };
  eva_clinic_lsx_profile_mirror_request: {
    Args: { p_client_id: string; p_empresa: string };
    Returns: Json;
  };
  eva_clinic_lsx_profile_mirror_status: {
    Args: { p_client_id: string; p_empresa: string };
    Returns: Json;
  };
  eva_clinic_native_terms_configure: {
    Args: {
      p_document_url: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_product_id: string;
      p_reason: string;
      p_version: string;
    };
    Returns: Json;
  };
  eva_clinic_native_terms_get: {
    Args: { p_empresa_id: string; p_product_id: string };
    Returns: Json;
  };
  eva_clinic_onboarding_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_clinic_paid_consultation_context: {
    Args: { p_request_id: string };
    Returns: Json;
  };
  eva_clinic_patient_readiness: {
    Args: {
      p_beneficiary_client_id?: string;
      p_empresa_id: string;
      p_product_id: string;
    };
    Returns: Json;
  };
  eva_clinic_patient_self_context: { Args: never; Returns: Json };
  eva_clinic_product_config_upsert: {
    Args: {
      p_base_url: string;
      p_default_agent_id: string;
      p_effect_mode: string;
      p_empresa_id: string;
      p_enabled: boolean;
      p_product_id: string;
      p_provider_key: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_clinic_relationship_upsert: {
    Args: {
      p_beneficiary_client_id: string;
      p_dependent_cpf?: string;
      p_dependent_phone?: string;
      p_empresa_id: string;
      p_id?: string;
      p_metadata?: Json;
      p_product_id: string;
      p_relationship_type: string;
      p_responsible_client_id: string;
      p_status?: string;
      p_valid_until?: string;
    };
    Returns: Json;
  };
  eva_clinic_uso_mes: {
    Args: { p_empresa: string; p_mes?: string };
    Returns: Json;
  };
  eva_clinica_gestao_resumo: {
    Args: { p_empresa: string; p_mes?: string };
    Returns: Json;
  };
  eva_cockpit_snapshot: {
    Args: {
      p_channel?: string;
      p_empresa_id: string;
      p_owner_kind?: string;
      p_period_end?: string;
      p_period_start?: string;
      p_product_id?: string;
    };
    Returns: Json;
  };
  eva_collaborator_benefit_grant: {
    Args: {
      p_empresa: string;
      p_phone?: string;
      p_reason: string;
      p_user_id: string;
    };
    Returns: Json;
  };
  eva_collaborator_benefit_grant_all: {
    Args: { p_empresa: string; p_reason: string };
    Returns: Json;
  };
  eva_collaborator_benefit_overview: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_collaborator_benefit_revoke: {
    Args: { p_benefit_id: string; p_empresa: string; p_reason: string };
    Returns: Json;
  };
  eva_command_approve: {
    Args: { p_command_id: string; p_reason?: string };
    Returns: Json;
  };
  eva_command_submit: {
    Args: {
      p_aggregate_id?: string;
      p_aggregate_type: string;
      p_command_type: string;
      p_dry_run?: boolean;
      p_empresa_id: string;
      p_idempotency_key?: string;
      p_payload?: Json;
      p_product_id?: string;
      p_reason_code?: string;
    };
    Returns: Json;
  };
  eva_company_goal_set: {
    Args: {
      p_empresa_id: string;
      p_period_month: string;
      p_reason?: string;
      p_target_cents: number;
    };
    Returns: Json;
  };
  eva_conversation_insight_suggestion_decide: {
    Args: { p_decision: string; p_suggestion_id: string };
    Returns: boolean;
  };
  eva_conversation_insights_overview: {
    Args: { p_days?: number; p_empresa_id: string };
    Returns: Json;
  };
  eva_conversation_return_to_ai: {
    Args: {
      p_conversation_id: string;
      p_customer_expectation: string;
      p_idempotency_key: string;
      p_next_action: string;
      p_outcome_code: string;
      p_summary: string;
    };
    Returns: Json;
  };
  eva_conversation_takeover: {
    Args: {
      p_conversation_id: string;
      p_idempotency_key: string;
      p_note: string;
      p_reason_code: string;
    };
    Returns: Json;
  };
  eva_crm_control_tower_snapshot: {
    Args: { p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_crm_etapa_automatica_reconciliar: {
    Args: { p_empresa: string; p_limit?: number };
    Returns: Json;
  };
  eva_crm_funil_resumo: {
    Args: { p_lead_ids?: string[]; p_pipeline: string };
    Returns: Json;
  };
  eva_crm_lead_acquisition: {
    Args: { p_empresa_id: string; p_lead_ids?: string[] };
    Returns: {
      capture_kind: string;
      channel: string;
      cost_center_key: string;
      first_touch_at: string;
      first_touch_status: string;
      generates_commission: boolean;
      has_consent: boolean;
      last_touch_at: string;
      lead_id: string;
      meta_campaign_id: string;
      owner_key: string;
      source_key: string;
      touches: number;
      utm_campaign: string;
      utm_content: string;
      utm_medium: string;
      utm_source: string;
      utm_term: string;
    }[];
  };
  eva_crm_lead_conversation_reconciliation_context: {
    Args: { p_lead_id: string };
    Returns: Json;
  };
  eva_crm_mobimedical_lead_archive_for_actor: {
    Args: {
      p_actor_user_id: string;
      p_expected_fingerprint_sha256: string;
      p_expected_lead_count: number;
      p_idempotency_key: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_crm_mobimedical_lead_archive_preview: {
    Args: { p_actor_user_id: string };
    Returns: Json;
  };
  eva_crm_relink_lead_conversation: {
    Args: {
      p_expected_conversation_id: string;
      p_idempotency_key: string;
      p_lead_id: string;
      p_reason: string;
      p_target_conversation_id: string;
    };
    Returns: Json;
  };
  eva_crm_status_real: {
    Args: { p_lead_ids: string[] };
    Returns: {
      chave: string;
      em: string;
      etapa_sinal: string;
      lead_id: string;
      rotulo: string;
    }[];
  };
  eva_customer_360: {
    Args: { p_customer_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_customer_360_current_moment: {
    Args: { p_customer_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_customer_ficha360: {
    Args: { p_empresa_id: string; p_lead_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_customer_type_agents_configure: {
    Args: { p_agents: Json; p_empresa_id: string; p_reason: string };
    Returns: Json;
  };
  eva_customer_type_agents_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_debt_summary: {
    Args: { p_business_unit_id?: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_diretoria_atencao: { Args: { p_empresa_id: string }; Returns: Json };
  eva_diretoria_cancel_plan_quote: {
    Args: { p_empresa: string; p_lead_or_contract: string };
    Returns: Json;
  };
  eva_disparo_hoje: {
    Args: {
      p_bloqueio_limite_pct?: number;
      p_empresa_id: string;
      p_sair_limite_pct?: number;
    };
    Returns: Json;
  };
  eva_dispatch_capacity_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_effect_switch_set: {
    Args: {
      p_canary_percent: number;
      p_effect_key: string;
      p_empresa_id: string;
      p_mode: string;
      p_product_id: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_executive_bi_summary: {
    Args: {
      p_empresa_id: string;
      p_period_end: string;
      p_period_start: string;
    };
    Returns: Json;
  };
  eva_finance_cash_receipt_confirm: {
    Args: { p_note: string; p_outcome: string; p_review_id: string };
    Returns: Json;
  };
  eva_finance_cash_receipt_list: {
    Args: { p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_finance_centers_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_cnpj_money_summary: {
    Args: { p_empresa_id: string; p_period_month?: string };
    Returns: Json;
  };
  eva_finance_command_center: {
    Args: {
      p_empresa_id: string;
      p_period_end: string;
      p_period_start: string;
    };
    Returns: Json;
  };
  eva_finance_contract_fines_manual_collection: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_cost_allocation_set: {
    Args: { p_empresa_id: string; p_shares: Json; p_supplier_key: string };
    Returns: Json;
  };
  eva_finance_cost_center_config: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_cost_center_result: {
    Args: { p_empresa_id: string; p_month: string };
    Returns: Json;
  };
  eva_finance_cost_center_save: {
    Args: {
      p_active: boolean;
      p_code: string;
      p_empresa_id: string;
      p_name: string;
      p_product_keys: string[];
    };
    Returns: Json;
  };
  eva_finance_cost_center_setup_defaults: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_create_debt: {
    Args: {
      p_business_unit_id: string;
      p_debt_type: string;
      p_empresa_id: string;
      p_indexer: string;
      p_installments: Json;
      p_interest_model: string;
      p_lender_name: string;
      p_maturity_date: string;
      p_nominal_rate_bps: number;
      p_principal_cents: number;
      p_reason: string;
      p_start_date: string;
    };
    Returns: string;
  };
  eva_finance_create_expense: {
    Args: {
      p_account_code: string;
      p_amount_cents: number;
      p_business_unit_id: string;
      p_competence_date: string;
      p_cost_center_id?: string;
      p_description: string;
      p_due_date: string;
      p_empresa_id: string;
      p_profit_center_id?: string;
      p_reason?: string;
      p_supplier_name: string;
    };
    Returns: string;
  };
  eva_finance_month_close_freeze: {
    Args: { p_empresa_id: string; p_period_month: string; p_reason: string };
    Returns: Json;
  };
  eva_finance_month_close_report: {
    Args: { p_empresa_id: string; p_period_month: string };
    Returns: Json;
  };
  eva_finance_payables_alerts: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_period_transition: {
    Args: {
      p_empresa_id: string;
      p_period_month: string;
      p_reason: string;
      p_target_status: string;
    };
    Returns: Json;
  };
  eva_finance_publish_business_calendar: {
    Args: {
      p_business_unit_id: string;
      p_calendar_year: number;
      p_empresa_id: string;
      p_holidays: Json;
      p_idempotency_key: string;
      p_jurisdiction_code: string;
      p_reason: string;
      p_source_reference: string;
      p_timezone_name: string;
    };
    Returns: Json;
  };
  eva_finance_reconciliation_alerts: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_finance_refund_decide: {
    Args: { p_approve: boolean; p_note?: string; p_request_id: string };
    Returns: Json;
  };
  eva_finance_refund_list: {
    Args: { p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_finance_refund_request: {
    Args: {
      p_amount_cents: number;
      p_empresa_id: string;
      p_payment_id: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_finance_refund_resolve: {
    Args: { p_note: string; p_outcome: string; p_request_id: string };
    Returns: Json;
  };
  eva_finance_register_debt_payment: {
    Args: {
      p_empresa_id: string;
      p_installment_id: string;
      p_paid_at: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_finance_reverse_internal_payment: {
    Args: { p_payment_id: string; p_reason: string };
    Returns: {
      amount_cents: number;
      confirmation_key: string | null;
      confirmed_by: string | null;
      created_at: string;
      empresa_id: string;
      id: string;
      installment_id: string;
      paid_at: string | null;
      payment_url: string | null;
      provider: string;
      provider_payment_id: string;
      raw_event_id: string | null;
      reversal_reason: string | null;
      reversed_at: string | null;
      status: string;
      updated_at: string;
    };
    SetofOptions: {
      from: "*";
      to: "eva_finance_payments";
      isOneToOne: true;
      isSetofReturn: false;
    };
  };
  eva_finance_review_financial_approval: {
    Args: { p_approval_id: string; p_decision: string; p_reason: string };
    Returns: Json;
  };
  eva_finance_submit_expense: {
    Args: {
      p_account_code: string;
      p_amount_cents: number;
      p_business_unit_id: string;
      p_competence_date: string;
      p_cost_center_id: string;
      p_description: string;
      p_due_date: string;
      p_empresa_id: string;
      p_evidence_ref?: string;
      p_idempotency_key: string;
      p_profit_center_id: string;
      p_reason: string;
      p_supplier_name: string;
    };
    Returns: Json;
  };
  eva_finance_submit_internal_receipt: {
    Args: {
      p_amount_cents: number;
      p_confirmation_key: string;
      p_empresa_id: string;
      p_evidence_ref?: string;
      p_installment_id: string;
      p_paid_at: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_finance_weekly_close_overview: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_week_start?: string;
    };
    Returns: Json;
  };
  eva_finance_weekly_close_submit: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_reason: string;
      p_week_start: string;
    };
    Returns: Json;
  };
  eva_finance_weekly_close_validate: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_reason: string;
      p_week_start: string;
    };
    Returns: Json;
  };
  eva_finance_weekly_compensation_configure: {
    Args: {
      p_business_unit_id: string;
      p_effective_from: string;
      p_employment_type: string;
      p_empresa_id: string;
      p_guaranteed_floor_cents?: number;
      p_guaranteed_floor_period?: string;
      p_idempotency_key?: string;
      p_reason?: string;
      p_source_reference: string;
      p_tiers: Json;
    };
    Returns: Json;
  };
  eva_financial_bootstrap_model: {
    Args: {
      p_base_month?: string;
      p_empresa_id: string;
      p_horizon_months?: number;
      p_name?: string;
      p_product_key?: string;
    };
    Returns: Json;
  };
  eva_financial_compare_capital_allocation: {
    Args: { p_cases: Json; p_empresa_id: string; p_question: string };
    Returns: Json;
  };
  eva_financial_context_snapshot: {
    Args: {
      p_empresa_id: string;
      p_period_month?: string;
      p_product_key?: string;
      p_scenario_code?: string;
    };
    Returns: Json;
  };
  eva_financial_generate_forecast: {
    Args: { p_model_version_id: string; p_scenario_code: string };
    Returns: Json;
  };
  eva_financial_generate_projected_statements: {
    Args: { p_model_version_id: string; p_scenario_code: string };
    Returns: Json;
  };
  eva_financial_health_brief: {
    Args: {
      p_empresa_id: string;
      p_period_month?: string;
      p_product_key?: string;
      p_scenario_code?: string;
    };
    Returns: Json;
  };
  eva_financial_intelligence_summary: {
    Args: {
      p_empresa_id: string;
      p_period_month?: string;
      p_product_key?: string;
      p_scenario_code?: string;
    };
    Returns: Json;
  };
  eva_financial_simulate: {
    Args: {
      p_model_version_id: string;
      p_overrides?: Json;
      p_question: string;
      p_scenario_code: string;
    };
    Returns: Json;
  };
  eva_financial_upsert_assumption: {
    Args: {
      p_driver_key: string;
      p_model_version_id: string;
      p_period_month?: string;
      p_rationale?: string;
      p_scenario_code: string;
      p_source_ref?: string;
      p_unit: string;
      p_value_numeric: number;
    };
    Returns: Json;
  };
  eva_flow_agent_create: {
    Args: {
      p_empresa: string;
      p_funcao: string;
      p_modelo?: string;
      p_nome: string;
      p_prompt: string;
      p_voz?: boolean;
    };
    Returns: Json;
  };
  eva_flow_create: {
    Args: {
      p_empresa: string;
      p_graph?: Json;
      p_kind?: string;
      p_name: string;
      p_product?: string;
      p_system_key?: string;
    };
    Returns: Json;
  };
  eva_flow_get: { Args: { p_flow: string }; Returns: Json };
  eva_flow_live_counts:
    | { Args: { p_flow: string }; Returns: Json }
    | { Args: { p_days: number; p_flow: string }; Returns: Json };
  eva_flow_node_leads: {
    Args: {
      p_days?: number;
      p_flow: string;
      p_limit?: number;
      p_node: string;
      p_offset?: number;
    };
    Returns: Json;
  };
  eva_flow_pause: { Args: { p_flow: string }; Returns: Json };
  eva_flow_pause_all: {
    Args: { p_empresa: string; p_reason?: string };
    Returns: Json;
  };
  eva_flow_pause_status: { Args: { p_empresa: string }; Returns: Json };
  eva_flow_publish: {
    Args: { p_flow: string; p_version: string };
    Returns: Json;
  };
  eva_flow_results: {
    Args: { p_days?: number; p_flow: string };
    Returns: Json;
  };
  eva_flow_resume_all: { Args: { p_empresa: string }; Returns: Json };
  eva_flow_runs_list: {
    Args: { p_flow: string; p_limit?: number; p_status?: string };
    Returns: Json;
  };
  eva_flow_save_draft: {
    Args: { p_flow: string; p_graph: Json; p_note?: string };
    Returns: Json;
  };
  eva_flow_simulate: {
    Args: { p_flow: string; p_lead_ficticio?: Json; p_version?: string };
    Returns: Json;
  };
  eva_flow_step_panel: {
    Args: { p_days?: number; p_flow: string };
    Returns: Json;
  };
  eva_flow_template_use: {
    Args: { p_empresa: string; p_template: string };
    Returns: Json;
  };
  eva_flow_templates: { Args: { p_empresa: string }; Returns: Json };
  eva_flow_test_targets: { Args: { p_empresa: string }; Returns: Json };
  eva_flows_list: { Args: { p_empresa: string }; Returns: Json };
  eva_followup_steps_get: { Args: { p_empresa: string }; Returns: Json };
  eva_followup_steps_set: {
    Args: {
      p_empresa: string;
      p_lead_minutes?: number[];
      p_proposal_minutes?: number[];
    };
    Returns: Json;
  };
  eva_followup_template_get: {
    Args: { p_empresa: string; p_kind: string; p_step: number };
    Returns: Json;
  };
  eva_followup_template_upsert: {
    Args: {
      p_active?: boolean;
      p_body: string;
      p_empresa: string;
      p_kind: string;
      p_step: number;
    };
    Returns: Json;
  };
  eva_franchise_bi_summary: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_period_end: string;
      p_period_start: string;
    };
    Returns: Json;
  };
  eva_franchise_calculate_month_close: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_period_month: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_franchise_customers: {
    Args: { p_business_unit_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_franchise_finance_summary: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_period_end: string;
      p_period_start: string;
    };
    Returns: Json;
  };
  eva_franchise_lsx_reference_register: {
    Args: {
      p_cost_per_life_cents: number;
      p_effective_from: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_max_lives: number;
      p_min_lives: number;
      p_reason: string;
      p_tier_code: string;
      p_version: string;
    };
    Returns: Json;
  };
  eva_franchise_lsx_references: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_franchise_management_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_franchise_submit_invoice: {
    Args: {
      p_amount_cents: number;
      p_closing_id: string;
      p_document_ref: string;
      p_empresa_id: string;
      p_invoice_number: string;
      p_reason: string;
    };
    Returns: string;
  };
  eva_franchise_tax_reference_register: {
    Args: {
      p_effective_from: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_rate_bps: number;
      p_reason: string;
      p_regime_detail: string;
      p_tax_regime: string;
      p_version: string;
    };
    Returns: Json;
  };
  eva_franchise_tax_references: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_franquia_aviso_lido: {
    Args: { p_aviso_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_franquia_comissao_prevista: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_franquia_desconto_decidir: {
    Args: {
      p_aprovar: boolean;
      p_empresa_id: string;
      p_nota?: string;
      p_pedido_id: string;
    };
    Returns: Json;
  };
  eva_franquia_desconto_solicitar: {
    Args: {
      p_business_unit_id: string;
      p_desconto_bps: number;
      p_empresa_id: string;
      p_lead_id: string;
      p_motivo: string;
    };
    Returns: Json;
  };
  eva_franquia_descontos: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_status?: string;
    };
    Returns: Json;
  };
  eva_franquia_membro_cadastrar: {
    Args: {
      p_ativo: boolean;
      p_business_unit_id: string;
      p_disponivel: boolean;
      p_empresa_id: string;
      p_motivo: string;
      p_papel: string;
      p_tipo_contrato: string;
      p_user_id: string;
    };
    Returns: Json;
  };
  eva_franquia_meu_acesso: { Args: { p_empresa_id: string }; Returns: Json };
  eva_franquia_meus_avisos: {
    Args: { p_empresa_id: string; p_somente_nao_lidos?: boolean };
    Returns: Json;
  };
  eva_franquia_painel_unidade: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_funil_acao_etapa:
    | {
        Args: {
          p_confirmar?: boolean;
          p_etapa: string;
          p_lead: string;
          p_motivo?: string;
        };
        Returns: Json;
      }
    | {
        Args: {
          p_cobrar_multa: boolean;
          p_confirmar: boolean;
          p_etapa: string;
          p_lead: string;
          p_motivo: string;
          p_motivo_dispensa: string;
        };
        Returns: Json;
      };
  eva_funil_reconciliar: {
    Args: { p_after?: string; p_empresa: string; p_limit?: number };
    Returns: Json;
  };
  eva_funnel13_apply: {
    Args: { p_empresa_id: string; p_pipeline_id: string };
    Returns: Json;
  };
  eva_funnel13_revert: {
    Args: { p_empresa_id: string; p_pipeline_id: string };
    Returns: Json;
  };
  eva_funnel13_status: {
    Args: { p_empresa_id: string; p_pipeline_id: string };
    Returns: Json;
  };
  eva_funnel_lead_history: { Args: { p_lead_id: string }; Returns: Json[] };
  eva_funnel_lead_profiles: {
    Args: { p_empresa_id: string; p_lead_ids: string[] };
    Returns: Json[];
  };
  eva_funnel_panel: { Args: { p_empresa_id: string }; Returns: Json };
  eva_funnel_send_link: {
    Args: { p_kind: string; p_lead_id: string };
    Returns: Json;
  };
  eva_funnel_take_over: { Args: { p_lead_id: string }; Returns: Json };
  eva_gateway_contas: { Args: { p_empresa_id: string }; Returns: Json };
  eva_gateway_token_save: {
    Args: {
      p_billing_account_id: string;
      p_empresa_id: string;
      p_reason: string;
      p_token: string;
    };
    Returns: Json;
  };
  eva_goals_publish_plan: {
    Args: { p_empresa_id: string; p_goal_plan_id: string; p_reason: string };
    Returns: Json;
  };
  eva_goals_summary: {
    Args: { p_empresa_id: string; p_period_month?: string };
    Returns: Json;
  };
  eva_google_ads_campaigns: {
    Args: { p_empresa_id: string; p_end: string; p_start: string };
    Returns: Json;
  };
  eva_google_ads_decide_change: {
    Args: { p_approve: boolean; p_note?: string; p_request_id: string };
    Returns: Json;
  };
  eva_google_ads_overview: { Args: { p_empresa_id: string }; Returns: Json };
  eva_google_ads_request_change: {
    Args: {
      p_action: string;
      p_campaign_id: string;
      p_empresa_id: string;
      p_new_daily_budget_cents?: number;
      p_reason?: string;
    };
    Returns: Json;
  };
  eva_hr_summary: {
    Args: { p_empresa_id: string; p_period_month?: string };
    Returns: Json;
  };
  eva_hr_update_salary: {
    Args: {
      p_active_from: string;
      p_empresa_id: string;
      p_reason: string;
      p_salary_cents: number;
      p_user_id: string;
    };
    Returns: string;
  };
  eva_inbound_unrouted_resolve: {
    Args: { p_id: string; p_status: string };
    Returns: {
      contact_name: string | null;
      contact_number: string;
      content: string | null;
      created_at: string;
      device_id: string;
      external_message_id: string;
      id: string;
      instance_name: string | null;
      media_type: Database["public"]["Enums"]["media_type"] | null;
      media_url: string | null;
      reason: string;
      resolved_at: string | null;
      resolved_by: string | null;
      status: string;
      updated_at: string;
    };
    SetofOptions: {
      from: "*";
      to: "inbound_routing_conflicts";
      isOneToOne: true;
      isSetofReturn: false;
    };
  };
  eva_incident_upsert: {
    Args: {
      p_empresa_id: string;
      p_id?: string;
      p_metadata: Json;
      p_owner: string;
      p_product_id: string;
      p_severity: string;
      p_status: string;
      p_title: string;
    };
    Returns: Json;
  };
  eva_infra_billing_config_set: {
    Args: { p_empresa_id: string; p_supplier_key: string; p_due_day: number; p_extra?: Json };
    Returns: Json;
  };
  eva_infra_billing_status: { Args: { p_empresa_id: string }; Returns: Json };
  eva_integration_spend_limit_save: {
    Args: {
      p_daily_cents: number;
      p_empresa: string;
      p_key: string;
      p_monthly_cents: number;
      p_pause_on_exceed: boolean;
      p_unit_cost?: number;
    };
    Returns: Json;
  };
  eva_integration_spend_resume: {
    Args: { p_empresa: string; p_key: string };
    Returns: Json;
  };
  eva_integration_spend_status: {
    Args: { p_empresa: string; p_key: string };
    Returns: Json;
  };
  eva_intercompany_pair_upsert: {
    Args: {
      p_amount_cents: number;
      p_counterparty_empresa_id: string;
      p_empresa_id: string;
      p_period_month: string;
      p_reason: string;
      p_source_reference: string;
    };
    Returns: Json;
  };
  eva_lead_action_history: {
    Args: {
      p_before?: string;
      p_empresa_id: string;
      p_limit?: number;
      p_seller_user_id?: string;
    };
    Returns: Json;
  };
  eva_lead_duplicate_dismiss: {
    Args: { p_empresa_id: string; p_suggestion_id: string };
    Returns: Json;
  };
  eva_lead_duplicates_list: {
    Args: { p_empresa_id: string; p_lead_id?: string; p_limit?: number };
    Returns: Json;
  };
  eva_lead_owner_transfer: {
    Args: { p_lead_id: string; p_reason: string; p_to_owner: string };
    Returns: Json;
  };
  eva_legal_hold_set: {
    Args: {
      p_active: boolean;
      p_empresa_id: string;
      p_reason: string;
      p_scope_key: string;
      p_scope_type: string;
    };
    Returns: Json;
  };
  eva_list_available_empresas: {
    Args: never;
    Returns: {
      id: string;
      name: string;
      role: string;
      slug: string;
    }[];
  };
  eva_live_map_snapshot: {
    Args: { p_empresa_id?: string; p_limit?: number; p_since?: string };
    Returns: Json;
  };
  eva_live_map_trace: { Args: { p_trace_id: string }; Returns: Json };
  eva_lsx_invoice_payables_refresh: { Args: { p_empresa_id: string }; Returns: Json };
  eva_lsx_minimum_invoice_setup: {
    Args: {
      p_empresa_id: string;
      p_monthly_minimum_cents: number;
      p_effective_from: string;
      p_due_day: number;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_lsx_supplier_set_flag: {
    Args: {
      p_empresa_id: string;
      p_enabled: boolean;
      p_flag_key: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_lsx_supplier_status: { Args: { p_empresa_id: string }; Returns: Json };
  eva_management_dre: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_end: string;
      p_period_start: string;
    };
    Returns: Json;
  };
  eva_mcp_control_snapshot: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_mcp_tool_policy_upsert: {
    Args: {
      p_allowed_agent_keys: string[];
      p_empresa_id: string;
      p_enabled: boolean;
      p_max_retries: number;
      p_pii_mode: string;
      p_product_id: string;
      p_reason: string;
      p_required_capabilities: string[];
      p_server_key: string;
      p_state_mode: string;
      p_timeout_ms: number;
      p_tool_name: string;
    };
    Returns: Json;
  };
  eva_meta_ads_action_cancel: {
    Args: { p_action_id: string };
    Returns: Json;
  };
  eva_meta_ads_action_request: {
    Args: {
      p_action: string;
      p_daily_budget_cents?: number;
      p_empresa_id: string;
      p_object_id: string;
      p_reason?: string;
      p_recommendation_code?: string;
    };
    Returns: Json;
  };
  eva_meta_ads_report: {
    Args: { p_empresa_id: string; p_end: string; p_start: string };
    Returns: Json;
  };
  eva_meta_ads_settings_save: {
    Args: {
      p_ad_account_ids?: string[];
      p_empresa_id: string;
      p_max_daily_budget_cents: number;
      p_max_increase_pct: number;
    };
    Returns: Json;
  };
  eva_mobipedidos_payment_account_save: {
    Args: {
      p_account_id: string | null;
      p_payload: Json;
      p_reason: string;
      p_restaurant_id: string;
    };
    Returns: Json;
  };
  eva_mobipedidos_payment_account_status: {
    Args: { p_account_id: string; p_reason: string; p_restaurant_id: string; p_status: string };
    Returns: Json;
  };
  eva_mobipedidos_payment_config: { Args: { p_restaurant_id: string }; Returns: Json };
  eva_mobipedidos_payment_config_save: {
    Args: { p_payload: Json; p_reason: string; p_restaurant_id: string };
    Returns: Json;
  };
  eva_mobipedidos_payment_secret_save: {
    Args: {
      p_account_id: string;
      p_kind: string;
      p_reason: string;
      p_restaurant_id: string;
      p_secret: string;
    };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_health: { Args: never; Returns: Json };
  eva_mobipedidos_backoffice_health_stores: { Args: never; Returns: Json };
  eva_mobipedidos_backoffice_onboarding: {
    Args: { p_limit?: number };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_channel_approve: {
    Args: { p_connection_id: string; p_evidence: string; p_external_merchant_id: string };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_failed_sales: {
    Args: { p_limit?: number };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_pendencies: { Args: never; Returns: Json };
  eva_mobipedidos_backoffice_store_channel_connections: {
    Args: { p_restaurant_id: string };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_store_channels: {
    Args: { p_restaurant_id: string };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_overview: { Args: never; Returns: Json };
  eva_mobipedidos_backoffice_store: {
    Args: { p_restaurant_id: string };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_stores: {
    Args: {
      p_cursor?: string;
      p_filter?: string;
      p_limit?: number;
      p_search?: string;
    };
    Returns: Json;
  };
  eva_mobipedidos_sale_reprocess: {
    Args: { p_sale_id: string; p_email: string; p_reason: string };
    Returns: Json;
  };
  eva_mobipedidos_backoffice_subscriptions: {
    Args: { p_after_id?: string; p_limit?: number; p_status?: string };
    Returns: Json;
  };
  eva_product_sale_link_create: { Args: { p_input: Json }; Returns: Json };
  eva_product_sales_list: { Args: { p_empresa_id: string; p_limit?: number }; Returns: Json };
  eva_mv_arvore: {
    Args: { p_empresa: string; p_produto?: string };
    Returns: Json;
  };
  eva_mv_biblioteca_inicializar: {
    Args: { p_empresa: string; p_pecas: Json; p_segmentos: Json };
    Returns: Json;
  };
  eva_mv_config_salvar: {
    Args: { p_dados: Json; p_empresa: string };
    Returns: undefined;
  };
  eva_mv_peca_duplicar: { Args: { p_peca: string }; Returns: string };
  eva_mv_peca_historico: { Args: { p_peca: string }; Returns: Json };
  eva_mv_peca_rollback: {
    Args: { p_historico_id: string; p_peca: string };
    Returns: number;
  };
  eva_mv_peca_salvar: {
    Args: { p_dados: Json; p_empresa: string; p_peca_id: string };
    Returns: string;
  };
  eva_mv_peca_status: {
    Args: { p_acao: string; p_motivo?: string; p_peca: string };
    Returns: string;
  };
  eva_mv_segmento_arquivar: {
    Args: { p_empresa: string; p_produto: string; p_slug: string };
    Returns: undefined;
  };
  eva_mv_segmento_salvar: {
    Args: { p_dados: Json; p_empresa: string };
    Returns: string;
  };
  eva_mv_segmentos_ordenar: {
    Args: { p_empresa: string; p_produto: string; p_slugs: string[] };
    Returns: number;
  };
  eva_my_operations: {
    Args: never;
    Returns: {
      capabilities: string[];
      empresa_id: string;
      name: string;
      role: string;
      slug: string;
    }[];
  };
  eva_my_runtime_context: { Args: { p_empresa_id: string }; Returns: Json };
  eva_next_best_action_proposals: {
    Args: { p_customer_id?: string; p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_nfse_certificate_status: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_nfse_file_get: {
    Args: { p_empresa_id: string; p_invoice_id: string; p_kind: string };
    Returns: Json;
  };
  eva_nfse_overview: {
    Args: { p_empresa_id: string; p_limit?: number; p_status?: string };
    Returns: Json;
  };
  eva_nfse_retry: {
    Args: { p_empresa_id: string; p_invoice_id: string };
    Returns: Json;
  };
  eva_nfse_set_certificate: {
    Args: { p_empresa_id: string; p_password: string; p_pfx_base64: string };
    Returns: Json;
  };
  eva_nfse_settings_save: {
    Args: { p_empresa_id: string; p_settings: Json };
    Returns: Json;
  };
  eva_operating_workspace_snapshot: {
    Args: { p_empresa_id: string; p_limit?: number; p_workspace: string };
    Returns: Json;
  };
  eva_patient_clinic_paid_prepare: {
    Args: { p_consent_accepted: boolean };
    Returns: Json;
  };
  eva_patient_clinic_paid_status: {
    Args: { p_sync_id: string };
    Returns: Json;
  };
  eva_patient_clinic_trial_eligibility: { Args: never; Returns: Json };
  eva_patient_clinic_trial_prepare: {
    Args: { p_consent_accepted: boolean };
    Returns: Json;
  };
  eva_patient_clinic_trial_signup_grant: { Args: never; Returns: Json };
  eva_patient_clinic_trial_status: {
    Args: { p_trial_id: string };
    Returns: Json;
  };
  eva_patient_consultation_history: {
    Args: { p_limit?: number };
    Returns: Json;
  };
  eva_patient_payment_options: { Args: never; Returns: Json };
  eva_patient_plan_annual_context: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_cancel: {
    Args: {
      p_contract_id: string;
      p_ip_hash?: string;
      p_quote_sha256: string;
      p_user_agent?: string;
    };
    Returns: Json;
  };
  eva_patient_plan_cancellation_quote: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_change_cancel: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_change_context: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_change_request: {
    Args: {
      p_contract_id: string;
      p_idempotency_key: string;
      p_plan_code: string;
    };
    Returns: Json;
  };
  eva_patient_plan_claim_dependent: { Args: never; Returns: Json };
  eva_patient_plan_contract_terms: { Args: never; Returns: Json };
  eva_patient_plan_dependent_remove_context: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_dependent_slot_assign: {
    Args: {
      p_contract_id: string;
      p_cpf: string;
      p_idempotency_key: string;
      p_phone?: string;
      p_slot_no: number;
    };
    Returns: Json;
  };
  eva_patient_plan_dependent_slot_remove: {
    Args: {
      p_contract_id: string;
      p_idempotency_key: string;
      p_slot_no: number;
    };
    Returns: Json;
  };
  eva_patient_plan_financial_context: { Args: never; Returns: Json };
  eva_patient_plan_identity_confirm: {
    Args: { p_cpf: string };
    Returns: Json;
  };
  eva_patient_plan_resume: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_plan_self_context: { Args: never; Returns: Json };
  eva_patient_plan_upgrade_context: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_portal_self_registration_status: {
    Args: never;
    Returns: Json;
  };
  eva_patient_postpaid_billing_accept: {
    Args: {
      p_contract_id: string;
      p_ip_hash?: string;
      p_terms_version_id: string;
      p_user_agent?: string;
    };
    Returns: Json;
  };
  eva_patient_postpaid_life_add: {
    Args: { p_contract_id: string; p_cpf: string; p_phone?: string };
    Returns: Json;
  };
  eva_patient_postpaid_life_remove: {
    Args: { p_contract_id: string; p_life_id: string };
    Returns: Json;
  };
  eva_patient_postpaid_lives: {
    Args: { p_contract_id: string };
    Returns: Json;
  };
  eva_patient_principal_self_confirm: {
    Args: {
      p_empresa: string;
      p_expected_fingerprint: string;
      p_idempotency_key: string;
      p_reason: string;
      p_same_person_confirmed: boolean;
      p_self_approval_reason: string;
    };
    Returns: Json;
  };
  eva_patient_principal_self_preview: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_patient_privacy_policy_status: { Args: never; Returns: Json };
  eva_patient_push_device_register: {
    Args: {
      p_app_variant: string;
      p_app_version: string;
      p_device_hash: string;
      p_platform: string;
      p_push_token: string;
    };
    Returns: Json;
  };
  eva_patient_push_device_unregister: {
    Args: { p_device_hash: string };
    Returns: Json;
  };
  eva_patient_sales_proposal_accept: {
    Args: { p_proposal_id: string; p_terms_version_id: string };
    Returns: Json;
  };
  eva_patient_sales_proposals: { Args: never; Returns: Json };
  eva_patient_terms_accept: {
    Args: {
      p_content_sha256: string;
      p_ip_hash?: string;
      p_user_agent?: string;
      p_version_id: string;
    };
    Returns: Json;
  };
  eva_patient_terms_status: { Args: never; Returns: Json };
  eva_patient_test_reset_complete: {
    Args: { p_operation_id: string };
    Returns: Json;
  };
  eva_patient_test_reset_prepare: {
    Args: { p_reason: string; p_target_id: string };
    Returns: Json;
  };
  eva_person_360: {
    Args: { p_empresa_id: string; p_target_user_id: string };
    Returns: Json;
  };
  eva_product_by_code: { Args: { p_code: string }; Returns: Json };
  eva_revenda_create: {
    Args: {
      p_code: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_leader_user_id: string;
      p_name: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_revenda_management_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_revenda_reassign_lead: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_lead_id: string;
      p_reason: string;
      p_seller_user_id: string;
    };
    Returns: Json;
  };
  eva_revenda_seller_commission_statement: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_revenda_seller_goal_set: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_period_month: string;
      p_reason: string;
      p_seller_user_id: string;
      p_target_cents: number;
    };
    Returns: Json;
  };
  eva_revenda_set_sales_ready: {
    Args: {
      p_business_unit_id: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_reason: string;
      p_sales_ready: boolean;
    };
    Returns: Json;
  };
  eva_revenda_share_statement: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_revenda_team_candidates: {
    Args: { p_business_unit_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_revenda_team_member_set: {
    Args: {
      p_active: boolean;
      p_business_unit_id: string;
      p_contract_type: string;
      p_empresa_id: string;
      p_idempotency_key: string;
      p_reason: string;
      p_seller_user_id: string;
    };
    Returns: Json;
  };
  eva_revenda_team_performance: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_revenda_workspace: {
    Args: {
      p_business_unit_id?: string;
      p_empresa_id: string;
      p_period_month?: string;
    };
    Returns: Json;
  };
  eva_roas_report: {
    Args: {
      p_empresa_id: string;
      p_end: string;
      p_start: string;
      p_usd_brl?: number;
    };
    Returns: Json;
  };
  eva_robot_get: {
    Args: { p_empresa: string; p_robot: string };
    Returns: Json;
  };
  eva_robot_restore: {
    Args: { p_empresa: string; p_robot: string; p_version: number };
    Returns: Json;
  };
  eva_robot_runtime_save: {
    Args: { p_empresa: string; p_runtime: Json; p_subject: string };
    Returns: Json;
  };
  eva_robot_save: {
    Args: {
      p_empresa: string;
      p_note?: string;
      p_payload: Json;
      p_robot: string;
    };
    Returns: Json;
  };
  eva_sales_autonomy_report: {
    Args: { p_empresa_id: string; p_from: string; p_to: string };
    Returns: Json;
  };
  eva_sales_preview_seller_period: {
    Args: {
      p_empresa_id: string;
      p_period_month: string;
      p_plan_id?: string;
      p_seller_user_id: string;
    };
    Returns: Json;
  };
  eva_sales_proposal_company_price_table: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_sales_proposal_link_revoke: {
    Args: { p_empresa_id: string; p_proposal_id: string };
    Returns: Json;
  };
  eva_sales_proposal_link_status: {
    Args: { p_empresa_id: string; p_lead_id: string };
    Returns: Json;
  };
  eva_sales_proposal_send: {
    Args: { p_empresa_id: string; p_input: Json };
    Returns: Json;
  };
  eva_seller_action_queue: {
    Args: { p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_seller_agenda_add: {
    Args: {
      p_due_at: string;
      p_empresa_id: string;
      p_lead_id: string;
      p_note?: string;
      p_remind_before_minutes?: number;
    };
    Returns: Json;
  };
  eva_seller_agenda_close: {
    Args: { p_empresa_id: string; p_id: string; p_status?: string };
    Returns: Json;
  };
  eva_seller_agenda_list: {
    Args: { p_empresa_id: string; p_include_closed?: boolean };
    Returns: Json;
  };
  eva_seller_commission_preview: {
    Args: { p_empresa_id: string; p_period_month?: string };
    Returns: Json;
  };
  eva_seller_handoff_briefs: {
    Args: { p_empresa_id: string; p_lead_ids: string[] };
    Returns: Json;
  };
  eva_seller_lead_timeline: {
    Args: { p_empresa_id: string; p_lead_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_seller_my_proposals: { Args: { p_empresa_id: string }; Returns: Json };
  eva_seller_proposal_cancel: {
    Args: { p_empresa_id: string; p_proposal_id: string };
    Returns: Json;
  };
  eva_seller_proposal_quote: {
    Args: {
      p_customer_kind: string;
      p_empresa_id: string;
      p_lives: number;
      p_plan_code: string;
    };
    Returns: Json;
  };
  eva_seller_proposal_save: {
    Args: { p_empresa_id: string; p_input: Json };
    Returns: Json;
  };
  eva_seller_proposals_for_lead: {
    Args: { p_empresa_id: string; p_lead_id: string };
    Returns: Json;
  };
  eva_seller_quick_reply_list: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_seller_quick_reply_save: {
    Args: {
      p_active?: boolean;
      p_body: string;
      p_empresa_id: string;
      p_id: string;
      p_team_id: string;
      p_title: string;
    };
    Returns: Json;
  };
  eva_seller_set_next_action: {
    Args: {
      p_empresa_id: string;
      p_lead_id: string;
      p_next_action_at: string;
      p_reason?: string;
    };
    Returns: Json;
  };
  eva_seller_set_opportunity_value: {
    Args: { p_empresa_id: string; p_lead_id: string; p_value: number };
    Returns: Json;
  };
  eva_seller_set_stage: {
    Args: { p_empresa_id: string; p_lead_id: string; p_stage_id: string };
    Returns: Json;
  };
  eva_seller_stage_options: {
    Args: { p_empresa_id: string; p_lead_id: string };
    Returns: Json;
  };
  eva_seller_workspace_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_set_device_product: {
    Args: {
      p_device_id: string;
      p_empresa_id: string;
      p_product_key: string;
    };
    Returns: Json;
  };
  eva_supervisor_commercial_summary: {
    Args: { p_empresa_id: string; p_period_month?: string };
    Returns: Json;
  };
  eva_supervisor_corrigir: { Args: { p_problema: string }; Returns: Json };
  eva_supervisor_customer_list: {
    Args: { p_cursor?: string; p_empresa_id: string; p_limit?: number };
    Returns: Json;
  };
  eva_supervisor_ignorar: {
    Args: { p_motivo: string; p_problema: string };
    Returns: Json;
  };
  eva_supervisor_limite_set: {
    Args: { p_chave: string; p_empresa: string; p_horas: number };
    Returns: Json;
  };
  eva_supervisor_problemas: {
    Args: {
      p_check?: string;
      p_empresa: string;
      p_lead?: string;
      p_limit?: number;
    };
    Returns: Json;
  };
  eva_supervisor_resumo: { Args: { p_empresa: string }; Returns: Json };
  eva_team_management_summary: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_team_ranking: {
    Args: {
      p_empresa_id: string;
      p_period_month?: string;
      p_team_id?: string;
    };
    Returns: Json;
  };
  eva_tender_approve_commission_pool: {
    Args: {
      p_allocations: Json;
      p_approved_pool_bps: number;
      p_empresa_id: string;
      p_realized_contribution_profit_cents: number;
      p_reason: string;
      p_tender_id: string;
    };
    Returns: string;
  };
  eva_tender_summary: { Args: { p_empresa_id: string }; Returns: Json };
  eva_unit_360: {
    Args: { p_business_unit_id: string; p_empresa_id: string };
    Returns: Json;
  };
  eva_vendedor_venda_criar: {
    Args: {
      p_documento?: string;
      p_empresa_id: string;
      p_nome: string;
      p_observacao?: string;
      p_telefone: string;
    };
    Returns: Json;
  };
  eva_voice_cost_report: {
    Args: { p_days?: number; p_empresa_id: string };
    Returns: Json;
  };
  eva_voice_economy_configure: {
    Args: {
      p_disabled_product_ids?: string[];
      p_empresa_id: string;
      p_enabled?: boolean;
      p_max_chars_per_day?: number;
      p_max_new_audios_per_day?: number;
      p_max_seconds?: number;
      p_new_audio_every_n_messages?: number;
      p_promote_after?: number;
      p_reason: string;
      p_voice_id?: string;
    };
    Returns: Json;
  };
  eva_voice_economy_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_voice_library_admin_list: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_voice_library_item_action: {
    Args: { p_action: string; p_item_id: string };
    Returns: boolean;
  };
  eva_whatsapp_campaign_allowlist_authorize: {
    Args: {
      p_campaign_id: string;
      p_empresa_id: string;
      p_expires_at: string;
      p_idempotency_key: string;
      p_max_attempts: number;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_whatsapp_campaign_reply_authorize: {
    Args: {
      p_campaign_id: string;
      p_empresa_id: string;
      p_expires_at: string;
      p_idempotency_key: string;
      p_max_attempts: number;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_whatsapp_official_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_whatsapp_official_register: {
    Args: {
      p_display_phone_number: string;
      p_empresa_id: string;
      p_name: string;
      p_phone_number_id: string;
      p_product_key: string;
      p_purposes: string[];
      p_reason: string;
      p_waba_id: string;
    };
    Returns: Json;
  };
  eva_whatsapp_official_set_purposes: {
    Args: { p_device_id: string; p_purposes: string[]; p_reason: string };
    Returns: Json;
  };
  eva_whatsapp_official_set_bm: {
    Args: { p_device_id: string; p_bm_key: string | null; p_reason: string };
    Returns: Json;
  };
  eva_whatsapp_official_sync_senders: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_blast_official_options: {
    Args: { p_campaign_id: string };
    Returns: Json;
  };
  eva_blast_official_configure: {
    Args: {
      p_campaign_id: string;
      p_template_id: string | null;
      p_variables: Json;
      p_device_ids: string[] | null;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_whatsapp_receptive_scope_activate: {
    Args: {
      p_agent_id: string;
      p_device_id: string;
      p_empresa_id: string;
      p_expires_at: string;
      p_idempotency_key: string;
      p_reason: string;
    };
    Returns: Json;
  };
  eva_whatsapp_reply_scope_overview: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_whatsapp_reply_scope_renew: {
    Args: {
      p_empresa_id: string;
      p_expires_at: string;
      p_idempotency_key: string;
      p_reason: string;
      p_scope_id: string;
    };
    Returns: Json;
  };
  eva_workflow_run_start: {
    Args: { p_input?: Json; p_mode?: string; p_workflow_version_id: string };
    Returns: Json;
  };
  eva_workflow_studio_snapshot: {
    Args: { p_empresa_id: string };
    Returns: Json;
  };
  eva_workflow_version_create: {
    Args: {
      p_definition: Json;
      p_description: string;
      p_empresa_id: string;
      p_name: string;
      p_product_id: string;
      p_workflow_key: string;
    };
    Returns: Json;
  };
  eva_workflow_version_publish: {
    Args: {
      p_reason: string;
      p_target_status: string;
      p_version_id: string;
    };
    Returns: Json;
  };
  get_email_operational_report:
    | { Args: { p_empresa_id: string; p_filters?: Json }; Returns: Json }
    | { Args: { p_filters?: Json }; Returns: Json };
  get_operational_report:
    | { Args: { p_empresa_id: string; p_filters?: Json }; Returns: Json }
    | { Args: { p_filters?: Json }; Returns: Json };
  retry_agent_message_job: {
    Args: { p_job_id: string };
    Returns: undefined;
  };
  save_agent_device_pool: {
    Args: { p_agent_id: string; p_devices: Json };
    Returns: undefined;
  };
  set_receptive_agent_reply_state: {
    Args: { p_agent_id: string; p_paused: boolean };
    Returns: undefined;
  };
  // Backoffice da Clínica (migration 20261106171000, #1063). Entradas à mão até o próximo gerado de
  // tipos do banco; a tela estreita o retorno em src/lib/eva/clinic-backoffice.ts.
  eva_bussola_list: {
    Args: {
      p_empresa: string;
      p_kind?: string;
      p_status?: string;
      p_owner?: string;
      p_overdue?: boolean;
      p_search?: string;
      p_limit?: number;
      p_offset?: number;
    };
    Returns: Json;
  };
  eva_bussola_create: {
    Args: {
      p_empresa: string;
      p_kind: string;
      p_title: string;
      p_body?: string;
      p_source?: string;
      p_visibility?: string;
      p_owner?: string;
      p_due_on?: string;
      p_review_on?: string;
      p_goal?: string;
      p_supersedes?: string;
      p_author_kind?: string;
    };
    Returns: Json;
  };
  eva_bussola_confirm: {
    Args: {
      p_empresa: string;
      p_id: string;
      p_source?: string;
      p_owner?: string;
      p_due_on?: string;
    };
    Returns: Json;
  };
  eva_bussola_set_state: {
    Args: { p_empresa: string; p_id: string; p_state: string; p_reason?: string };
    Returns: Json;
  };
  eva_bussola_triage: {
    Args: {
      p_empresa: string;
      p_id: string;
      p_decision: string;
      p_reason: string;
      p_answers: Json;
    };
    Returns: Json;
  };
  eva_bussola_archive: {
    Args: { p_empresa: string; p_id: string; p_reason: string };
    Returns: Json;
  };
  eva_clinic_backoffice_pendencies: {
    Args: { p_empresa: string };
    Returns: Json;
  };
  eva_clinic_backoffice_patients: {
    Args: {
      p_empresa: string;
      p_search?: string;
      p_status?: string;
      p_limit?: number;
      p_offset?: number;
    };
    Returns: Json;
  };
  eva_clinic_backoffice_consultations: {
    Args: {
      p_empresa: string;
      p_status?: string;
      p_days?: number;
      p_limit?: number;
      p_offset?: number;
    };
    Returns: Json;
  };
  eva_clinic_backoffice_lsx_health: {
    Args: { p_empresa: string };
    Returns: Json;
  };
};
