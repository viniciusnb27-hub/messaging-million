-- Browser clients keep the RLS row filters, but no longer have table-level
-- SELECT access to credential-bearing columns. Service-role Edge Functions are
-- unaffected and use the private-schema copies introduced in the prior migration.

BEGIN;

REVOKE SELECT ON public.devices FROM authenticated;
GRANT SELECT (
  id, user_id, name, provider, instance_name, phone_number, status, qr_code,
  pair_code, last_connected_at, created_at, health_score
) ON public.devices TO authenticated;

REVOKE SELECT ON public.agents FROM authenticated;
GRANT SELECT (
  id, user_id, name, type, status, transfer_number, transfer_trigger,
  llm_provider, llm_model, prompt_compiled, custom_prompt_enabled,
  followup_start_message, followup_max, followup_interval_minutes, restrictions,
  crm_enabled, crm_pipeline_id, crm_default_stage_id, crm_assignment,
  created_at, updated_at
) ON public.agents TO authenticated;

REVOKE SELECT ON public.agent_clinic_config FROM authenticated;
GRANT SELECT (
  id, agent_id, enabled, base_url, registration_link, required_fields,
  free_consult_label, portal_url, scheduling_enabled, pronto_atendimento_enabled,
  magic_link_enabled, payment_flow, sla_minutes, pricing_rules,
  path1_specialty_ids, path2_specialty_ids, free_trial_enabled,
  free_trial_tag_name, free_trial_days, free_trial_set_expiry,
  keep_open_after_account, created_at, updated_at
) ON public.agent_clinic_config TO authenticated;

REVOKE SELECT ON public.chip_warmups FROM authenticated;
GRANT SELECT (id, user_id, provider, api_url, instance_name, status, created_at)
ON public.chip_warmups TO authenticated;

COMMIT;
