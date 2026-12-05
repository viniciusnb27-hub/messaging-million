-- Carga MobiMedical (licitação), parte 90: apaga tudo o que a carga criou.
--
-- Só na homologação (mesma trava). Remove as linhas com id c4a0..., os eventos
-- evt_carga_* e o schema carga. Os dados do seed (ids e7a0...) ficam.
-- Rode em lotes se a base estiver grande (cada DELETE é uma transação).

do $trava$
begin
  if coalesce((select s.description from vault.secrets s where s.name = 'eva_environment_marker'), '')
       not in ('eva-homolog:tvgxoxlpdpwxbndlncdy', 'eva-carga-descartavel:local') then
    raise exception 'TRAVA_CARGA: este banco não é a homologação EVA';
  end if;
end
$trava$;

-- Gatilhos de usuário (guardas de arquivo, auditoria, comissão) ficam
-- desligados só dentro desta transação, como no gerador.
do $limpar$
declare v_t text;
  v_tabelas text[] := array['private.eva_clinic_received_entitlements', 'public.eva_clinic_entitlements', 'public.eva_client_relationships', 'private.eva_patient_plan_slots', 'private.eva_finance_accepted_sale_checkout_intents', 'private.eva_finance_asaas_payment_correlations', 'private.eva_finance_asaas_event_inbox', 'public.eva_finance_receivables', 'public.eva_finance_payments', 'public.eva_finance_installments', 'public.eva_commands', 'public.eva_event_ledger', 'public.eva_finance_contracts', 'public.eva_finance_customers', 'private.eva_patient_auth_devices', 'private.eva_patient_auth_accounts', 'private.eva_patient_terms_acceptances', 'public.eva_client_auth_links', 'public.crm_lead_identities', 'public.crm_leads', 'public.eva_identity_profiles', 'public.user_roles', 'public.profiles'];
begin
  foreach v_t in array v_tabelas loop execute format('alter table %s disable trigger user', v_t); end loop;
  -- Filhas primeiro (chaves estrangeiras).
  delete from private.eva_clinic_received_entitlements where entitlement_id::text like 'c4a0%'
    or entitlement_id in (select id from public.eva_clinic_entitlements where client_id::text like 'c4a0%');
  delete from public.eva_clinic_entitlements where id::text like 'c4a0%' or client_id::text like 'c4a0%';
  delete from public.eva_client_relationships where id::text like 'c4a0%' or responsible_client_id::text like 'c4a0%';
  delete from private.eva_patient_plan_slots where id::text like 'c4a0%' or contract_id::text like 'c4a0%';
  delete from private.eva_finance_accepted_sale_checkout_intents where contract_id::text like 'c4a0%';
  delete from private.eva_finance_asaas_payment_correlations where source_contract_id::text like 'c4a0%';
  delete from private.eva_finance_asaas_event_inbox where event_id like 'evt_carga_%';
  delete from public.eva_finance_receivables where source_contract_id::text like 'c4a0%';
  delete from public.eva_finance_payments where installment_id in (
    select id from public.eva_finance_installments where contract_id::text like 'c4a0%');
  delete from public.eva_finance_installments where contract_id::text like 'c4a0%';
  delete from public.eva_event_ledger where aggregate_id::text like 'c4a0%';
  delete from public.eva_commands where id::text like 'c4a0%' or aggregate_id::text like 'c4a0%';
  delete from public.eva_finance_contracts where id::text like 'c4a0%';
  delete from public.eva_finance_customers where id::text like 'c4a0%';
  delete from private.eva_patient_auth_devices where user_id::text like 'c4a0%';
  delete from private.eva_patient_auth_accounts where user_id::text like 'c4a0%';
  delete from private.eva_patient_terms_acceptances where user_id::text like 'c4a0%';
  delete from public.eva_client_auth_links where user_id::text like 'c4a0%';
  delete from public.crm_lead_identities where lead_id::text like 'c4a0%';
  delete from public.crm_leads where id::text like 'c4a0%';
  delete from public.eva_identity_profiles where user_id::text like 'c4a0%';
  delete from public.user_roles where user_id::text like 'c4a0%';
  delete from public.profiles where id::text like 'c4a0%';
  delete from auth.sessions where user_id::text like 'c4a0%';
  delete from auth.identities where user_id::text like 'c4a0%';
  delete from auth.users where id::text like 'c4a0%';
  foreach v_t in array v_tabelas loop execute format('alter table %s enable trigger user', v_t); end loop;
end
$limpar$;

drop schema if exists carga cascade;
