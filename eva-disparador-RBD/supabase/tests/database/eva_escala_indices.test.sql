begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

select has_index('public', 'agent_message_jobs', 'agent_message_jobs_processing_claimed_idx',
  'the reply queue can find stale processing jobs without a table scan');
select has_index('public', 'agent_message_jobs', 'agent_message_jobs_agent_id_idx',
  'the OTP route check "agent has no jobs" uses an index');
select has_index('private', 'eva_whatsapp_agent_reply_scopes', 'eva_whatsapp_agent_reply_scopes_claim_idx',
  'the claim finds the active scope of a device and agent directly');
select has_index('public', 'eva_client_auth_links', 'eva_client_auth_links_user_idx',
  'portal scope helpers look up auth links by user_id');
select has_index('private', 'eva_patient_plan_slots', 'eva_patient_plan_slots_holder_idx',
  'plan slots are found by holder');
select has_index('public', 'eva_finance_receivables', 'eva_finance_receivables_contract_idx',
  'receivables are found by contract');
select has_index('public', 'eva_finance_payments', 'eva_finance_payments_installment_idx',
  'payments are found by installment');
select has_index('public', 'eva_finance_contracts', 'eva_finance_contracts_lead_idx',
  'the portal Financeiro finds the contracts of a patient');
select has_index('public', 'crm_leads', 'crm_leads_empresa_created_idx',
  'CRM lead pages are ordered by an index');
select has_index('public', 'crm_leads', 'crm_leads_contact_number_digits_idx',
  'normalized phone lookups use an expression index');
select has_index('public', 'message_delivery_outbox', 'message_delivery_outbox_idempotency_prefix_idx',
  'the outbox idempotency prefix LIKE uses an index');
select hasnt_function('private', 'eva_escala_index', array['text', 'text', 'text[]', 'text'],
  'the migration helper is dropped');

select * from finish();
rollback;
