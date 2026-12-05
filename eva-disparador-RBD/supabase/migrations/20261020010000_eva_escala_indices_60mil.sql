-- Scale readiness for 60k customers (escala 60 mil): indexes only.
-- Measured on a local Postgres 17 seeded with 280k crm_leads (60k holders,
-- 120k dependents), 100k conversations, 500k messages, 250k agent jobs and
-- ~1.4M finance rows, with prod Micro settings (shared_buffers 256MB,
-- work_mem 3.5MB). Each index matches a real query shape of the app, the
-- workers or an RPC; without it that query is a sequential scan whose cost
-- grows with the table:
--   * claim_agent_message_jobs (the WhatsApp reply queue, ~1 call/s): its OR
--     of "due" and "stale processing" could only use the due index, so it
--     scanned the whole table; with the processing index the planner does a
--     BitmapOr, and the active-scope index stops the per-job scope scan.
--     410 ms -> 21 ms p50 at 250k jobs;
--   * the self-registration OTP route checks that its agent has no jobs:
--     with no agent_id index that is a full scan on every OTP tick
--     (83 -> 13 ms);
--   * portal: auth links by user_id, plan slots by holder/claimed user,
--     dependents by beneficiary;
--   * finance: receivables by empresa/status and by contract, payments by
--     installment, contracts by lead and by customer (portal Financeiro,
--     command center, cash forecast, franchise customers);
--   * CRM: lead pages ordered by created_at, phone lookups by the exact
--     normalized expression the auth/recovery RPCs use, outbox idempotency
--     prefix (LIKE 'agent:<job>:%');
--   * foreign keys pointing at crm_leads, conversations, messages and the
--     finance core from tables that grow with patients and messages, so a
--     parent delete or a child lookup is not a scan.
-- Additive only: no function, policy, grant or data changes. Prod and the
-- repository have diverged, so every index is created only when its table and
-- columns exist. The tables are small today, so a plain (non-concurrent)
-- build takes milliseconds inside the migration transaction.
begin;

create function private.eva_escala_index(
  p_table text,
  p_name text,
  p_columns text[],
  p_definition text
) returns void language plpgsql set search_path = '' as $$
begin
  if to_regclass(p_table) is null then
    raise notice 'escala index % skipped: % does not exist', p_name, p_table;
    return;
  end if;
  if exists (
    select 1 from unnest(p_columns) c(name)
    where not exists (
      select 1 from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(p_table) and a.attname = c.name and a.attnum > 0 and not a.attisdropped
    )
  ) then
    raise notice 'escala index % skipped: missing column on %', p_name, p_table;
    return;
  end if;
  execute format('create index if not exists %I on %s %s', p_name, p_table, p_definition);
end;
$$;

-- WhatsApp reply queue and its workers.
select private.eva_escala_index('public.agent_message_jobs', 'agent_message_jobs_processing_claimed_idx',
  array['claimed_at','conversation_id','status'], '(claimed_at, conversation_id) where status = ''processing''');
select private.eva_escala_index('public.agent_message_jobs', 'agent_message_jobs_agent_id_idx',
  array['agent_id'], '(agent_id)');
select private.eva_escala_index('public.agent_message_jobs', 'agent_message_jobs_campaign_id_idx',
  array['campaign_id'], '(campaign_id) where campaign_id is not null');
select private.eva_escala_index('private.eva_whatsapp_agent_reply_scopes', 'eva_whatsapp_agent_reply_scopes_claim_idx',
  array['device_id','agent_id','empresa_id','active'], '(device_id, agent_id, empresa_id) where active');
select private.eva_escala_index('private.eva_voice_transcription_jobs', 'eva_voice_transcription_jobs_processing_idx',
  array['claimed_at','state'], '(claimed_at) where state = ''processing''');
select private.eva_escala_index('public.blast_campaigns', 'blast_campaigns_agent_id_idx',
  array['agent_id'], '(agent_id)');
select private.eva_escala_index('public.message_delivery_outbox', 'message_delivery_outbox_idempotency_prefix_idx',
  array['idempotency_key'], '(idempotency_key text_pattern_ops) where idempotency_key is not null');
select private.eva_escala_index('public.conversations', 'conversations_empresa_last_message_idx',
  array['empresa_id','last_message_at'], '(empresa_id, last_message_at desc)');
select private.eva_escala_index('public.conversations', 'conversations_last_message_idx',
  array['last_message_at'], '(last_message_at desc)');
select private.eva_escala_index('public.blast_contacts', 'blast_contacts_sent_device_phone_idx',
  array['sent_device_id','phone'], '(sent_device_id, phone) where sent_device_id is not null');

-- CRM leads (patients, dependents and leads all live here).
select private.eva_escala_index('public.crm_leads', 'crm_leads_empresa_created_idx',
  array['empresa_id','created_at','id'], '(empresa_id, created_at desc, id desc)');
select private.eva_escala_index('public.crm_leads', 'crm_leads_pipeline_created_idx',
  array['pipeline_id','created_at','id'], '(pipeline_id, created_at desc, id desc)');
select private.eva_escala_index('public.crm_leads', 'crm_leads_contact_number_digits_idx',
  array['contact_number'], '((regexp_replace(coalesce(contact_number, ''''), ''[^0-9]'', '''', ''g'')))');

-- Patient portal scope.
select private.eva_escala_index('public.eva_client_auth_links', 'eva_client_auth_links_user_idx',
  array['user_id','status'], '(user_id, status)');
select private.eva_escala_index('public.eva_client_relationships', 'eva_client_relationships_beneficiary_idx',
  array['beneficiary_client_id','empresa_id','status'], '(beneficiary_client_id, empresa_id) where status = ''ACTIVE''');
select private.eva_escala_index('public.eva_client_relationships', 'eva_client_relationships_responsible_idx',
  array['responsible_client_id','empresa_id'], '(responsible_client_id, empresa_id)');
select private.eva_escala_index('public.eva_clinic_entitlements', 'eva_clinic_entitlements_client_idx',
  array['client_id','empresa_id'], '(client_id, empresa_id)');
select private.eva_escala_index('private.eva_patient_plan_slots', 'eva_patient_plan_slots_holder_idx',
  array['holder_client_id'], '(holder_client_id)');
select private.eva_escala_index('private.eva_patient_plan_slots', 'eva_patient_plan_slots_beneficiary_idx',
  array['beneficiary_client_id'], '(beneficiary_client_id) where beneficiary_client_id is not null');
select private.eva_escala_index('private.eva_patient_plan_slots', 'eva_patient_plan_slots_claimed_user_idx',
  array['claimed_user_id'], '(claimed_user_id) where claimed_user_id is not null');
select private.eva_escala_index('private.eva_finance_postpaid_lives', 'eva_finance_postpaid_lives_claimed_user_idx',
  array['claimed_user_id'], '(claimed_user_id) where claimed_user_id is not null');

-- Finance core.
select private.eva_escala_index('public.eva_finance_receivables', 'eva_finance_receivables_empresa_status_idx',
  array['empresa_id','status'], '(empresa_id, status)');
select private.eva_escala_index('public.eva_finance_receivables', 'eva_finance_receivables_contract_idx',
  array['source_contract_id'], '(source_contract_id) where source_contract_id is not null');
select private.eva_escala_index('public.eva_finance_payments', 'eva_finance_payments_installment_idx',
  array['installment_id','created_at'], '(installment_id, created_at desc)');
select private.eva_escala_index('public.eva_finance_contracts', 'eva_finance_contracts_lead_idx',
  array['empresa_id','source_lead_id','created_at'], '(empresa_id, source_lead_id, created_at desc) where source_lead_id is not null');
select private.eva_escala_index('public.eva_finance_contracts', 'eva_finance_contracts_customer_idx',
  array['customer_id'], '(customer_id)');
select private.eva_escala_index('public.eva_finance_customers', 'eva_finance_customers_lead_idx',
  array['source_lead_id'], '(source_lead_id) where source_lead_id is not null');
select private.eva_escala_index('public.eva_finance_contract_items', 'eva_finance_contract_items_contract_idx',
  array['contract_id'], '(contract_id)');
select private.eva_escala_index('private.eva_finance_management_entries', 'eva_finance_management_entries_contract_idx',
  array['contract_id'], '(contract_id) where contract_id is not null');
select private.eva_escala_index('private.eva_finance_management_entries', 'eva_finance_management_entries_customer_idx',
  array['customer_id'], '(customer_id) where customer_id is not null');
select private.eva_escala_index('private.eva_franchise_customer_assignments', 'eva_franchise_customer_assignments_contract_idx',
  array['contract_id'], '(contract_id)');
select private.eva_escala_index('private.eva_franchise_customer_assignments', 'eva_franchise_customer_assignments_customer_idx',
  array['customer_id'], '(customer_id)');
select private.eva_escala_index('private.eva_finance_asaas_payment_correlations', 'eva_finance_asaas_payment_correlations_contract_idx',
  array['source_contract_id'], '(source_contract_id) where source_contract_id is not null');
select private.eva_escala_index('private.eva_finance_asaas_payment_correlations', 'eva_finance_asaas_payment_correlations_beneficiary_idx',
  array['beneficiary_client_id'], '(beneficiary_client_id)');
select private.eva_escala_index('private.eva_sales_commission_entitlements', 'eva_sales_commission_entitlements_contract_idx',
  array['contract_id'], '(contract_id)');
select private.eva_escala_index('private.eva_sales_commission_settlements', 'eva_sales_commission_settlements_payment_idx',
  array['payment_id'], '(payment_id)');
select private.eva_escala_index('private.eva_franchise_share_entries', 'eva_franchise_share_entries_payment_idx',
  array['payment_id'], '(payment_id)');

-- Foreign keys to crm_leads / conversations / messages from growing tables.
select private.eva_escala_index('public.crm_lead_identities', 'crm_lead_identities_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('public.crm_lead_origins', 'crm_lead_origins_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('public.crm_lead_audit_events', 'crm_lead_audit_events_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('public.crm_contact_preferences', 'crm_contact_preferences_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('public.crm_campaign_snapshot_recipients', 'crm_campaign_snapshot_recipients_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('public.crm_campaign_delivery_events', 'crm_campaign_delivery_events_lead_idx',
  array['lead_id'], '(lead_id) where lead_id is not null');
select private.eva_escala_index('public.crm_campaign_lead_journey', 'crm_campaign_lead_journey_contact_idx',
  array['contact_id'], '(contact_id) where contact_id is not null');
select private.eva_escala_index('public.crm_lead_inbound_requests', 'crm_lead_inbound_requests_lead_idx',
  array['lead_id'], '(lead_id) where lead_id is not null');
select private.eva_escala_index('public.eva_clinic_provider_bindings', 'eva_clinic_provider_bindings_client_idx',
  array['client_id','empresa_id'], '(client_id, empresa_id)');
select private.eva_escala_index('public.eva_clinic_appointment_requests', 'eva_clinic_appointment_requests_beneficiary_idx',
  array['beneficiary_client_id','empresa_id'], '(beneficiary_client_id, empresa_id)');
select private.eva_escala_index('public.eva_clinic_appointment_requests', 'eva_clinic_appointment_requests_responsible_idx',
  array['responsible_client_id','empresa_id'], '(responsible_client_id, empresa_id)');
select private.eva_escala_index('private.eva_crm_lead_materialization_events', 'eva_crm_lead_materialization_events_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('private.eva_crm_lead_materialization_events', 'eva_crm_lead_materialization_events_conversation_idx',
  array['conversation_id'], '(conversation_id)');
select private.eva_escala_index('private.eva_clinic_native_patient_onboardings', 'eva_clinic_native_patient_onboardings_client_idx',
  array['client_id'], '(client_id)');
select private.eva_escala_index('private.eva_clinic_financial_syncs', 'eva_clinic_financial_syncs_client_idx',
  array['client_id'], '(client_id)');
select private.eva_escala_index('private.eva_clinic_financial_reconciliations', 'eva_clinic_financial_reconciliations_client_idx',
  array['client_id'], '(client_id)');
select private.eva_escala_index('private.eva_clinic_consultation_terminal_receipts', 'eva_clinic_consultation_terminal_receipts_client_idx',
  array['client_id'], '(client_id)');
select private.eva_escala_index('private.eva_clinic_trial_provisionings', 'eva_clinic_trial_provisionings_client_idx',
  array['client_id'], '(client_id)');
select private.eva_escala_index('private.eva_clinic_emergency_sessions', 'eva_clinic_emergency_sessions_beneficiary_idx',
  array['beneficiary_client_id'], '(beneficiary_client_id)');
select private.eva_escala_index('private.eva_clinic_whatsapp_video_sessions', 'eva_clinic_whatsapp_video_sessions_beneficiary_idx',
  array['beneficiary_client_id'], '(beneficiary_client_id)');
select private.eva_escala_index('private.eva_clinic_whatsapp_video_sessions', 'eva_clinic_whatsapp_video_sessions_conversation_idx',
  array['conversation_id'], '(conversation_id)');
select private.eva_escala_index('private.eva_collaborator_benefits', 'eva_collaborator_benefits_beneficiary_idx',
  array['beneficiary_client_id'], '(beneficiary_client_id)');
select private.eva_escala_index('private.eva_patient_first_access_challenges', 'eva_patient_first_access_challenges_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('private.eva_patient_first_access_challenges', 'eva_patient_first_access_challenges_conversation_idx',
  array['conversation_id'], '(conversation_id)');
select private.eva_escala_index('private.eva_patient_whatsapp_clinic_guest_handoffs', 'eva_patient_whatsapp_clinic_guest_handoffs_lead_idx',
  array['lead_id'], '(lead_id)');
select private.eva_escala_index('private.eva_patient_whatsapp_clinic_guest_handoffs', 'eva_patient_whatsapp_clinic_guest_handoffs_conversation_idx',
  array['conversation_id'], '(conversation_id)');
select private.eva_escala_index('private.eva_whatsapp_agent_reply_scopes', 'eva_whatsapp_agent_reply_scopes_conversation_fk_idx',
  array['conversation_id'], '(conversation_id) where conversation_id is not null');
select private.eva_escala_index('private.eva_whatsapp_agent_reply_scope_reservations', 'eva_whatsapp_agent_reply_scope_reservations_conversation_idx',
  array['conversation_id'], '(conversation_id)');
select private.eva_escala_index('private.eva_whatsapp_agent_reply_scope_reservations', 'eva_whatsapp_agent_reply_scope_reservations_message_idx',
  array['inbound_message_id'], '(inbound_message_id)');
select private.eva_escala_index('private.eva_voice_transcription_jobs', 'eva_voice_transcription_jobs_conversation_idx',
  array['conversation_id'], '(conversation_id) where conversation_id is not null');
select private.eva_escala_index('public.eva_conversation_control_receipts', 'eva_conversation_control_receipts_conversation_idx',
  array['conversation_id'], '(conversation_id)');

drop function private.eva_escala_index(text, text, text[], text);

commit;
