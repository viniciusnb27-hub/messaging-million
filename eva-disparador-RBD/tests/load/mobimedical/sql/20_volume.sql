-- Carga MobiMedical (licitação), parte 20: gerador de volume.
--
-- carga.gerar(de, ate, meses) grava os titulares de..ate (inclusive) com
-- todas as vidas, contrato, faturas dos últimos `meses` meses, pagamentos,
-- recebíveis, eventos do Asaas já processados, vagas de dependente, vínculos
-- e cobertura clínica. O formato de cada linha copia o que o checkout real
-- grava (seed parte 30, família "Paula"), só que direto em SQL.
--
-- Por que direto e não pelas RPCs: a compra real custa ~10 RPCs por titular;
-- 1 milhão de titulares levaria dias. As RPCs reais são medidas à parte
-- (30_explain.sql e os testes k6).
--
-- Os gatilhos de usuário das tabelas tocadas ficam desligados durante o lote
-- (auditoria, comissão, guarda de arquivo etc.) e voltam no fim da mesma
-- transação. As linhas derivadas que esses gatilhos criariam e que as telas
-- leem (identidade do lead, cobertura) são gravadas aqui explicitamente.
--
-- Uso (um lote por chamada; cada lote é uma transação):
--   select carga.gerar(1, 20000, 3);
--   select carga.gerar(20001, 40000, 3);

create or replace function carga.gerar(p_de bigint, p_ate bigint, p_meses integer default 3)
returns jsonb
language plpgsql
set search_path = ''
set statement_timeout = '0'
as $$
declare
  v_mm_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_pipe constant uuid := 'e7a00010-0000-4000-8000-000000000001';
  v_stage constant uuid := 'e7a00011-0000-4000-8000-000000000004';
  v_account constant text := 'homolog-asaas-sandbox';
  v_mm uuid;
  v_pw text;
  v_terms record;
  v_tabelas text[] := array[
    'public.crm_leads', 'public.crm_lead_identities', 'public.profiles', 'public.user_roles',
    'public.eva_identity_profiles', 'public.eva_client_auth_links', 'public.eva_finance_customers',
    'public.eva_finance_contracts', 'public.eva_finance_installments', 'public.eva_finance_payments',
    'public.eva_finance_receivables', 'private.eva_finance_asaas_event_inbox',
    'private.eva_finance_asaas_payment_correlations', 'private.eva_finance_accepted_sale_checkout_intents',
    'private.eva_patient_plan_slots', 'public.eva_client_relationships', 'public.eva_clinic_entitlements',
    'private.eva_clinic_received_entitlements', 'public.eva_commands'];
  v_t text;
  v_inicio timestamptz := clock_timestamp();
  v_vidas bigint;
begin
  perform carga.assert_homolog();
  if p_de < 1 or p_ate < p_de or p_ate - p_de >= 100000 or p_meses not between 1 and 24 then
    raise exception 'carga.gerar: lote inválido (de=%, ate=%, meses=%)', p_de, p_ate, p_meses;
  end if;
  select id into strict v_mm from public.eva_products where code = 'MOBIMEDICAL';
  select version_id, content_sha256 into v_terms
    from private.eva_patient_terms_versions order by created_at desc limit 1;
  -- Um hash bcrypt só para todos (custo de 1 bcrypt, não de milhões).
  -- A senha vem da sessão: set carga.senha = '...'; sem ela, login desligado.
  v_pw := case when nullif(current_setting('carga.senha', true), '') is null then ''
               else extensions.crypt(current_setting('carga.senha'), extensions.gen_salt('bf')) end;

  foreach v_t in array v_tabelas loop
    execute format('alter table %s disable trigger user', v_t);
  end loop;

  create temp table if not exists carga_tit (
    t bigint primary key, code text, offer_n integer, cents integer, vidas integer, dia integer
  ) on commit drop;
  truncate carga_tit;
  insert into carga_tit
  select g, p.code, p.offer_n, p.cents, p.vidas, (g % 28)::integer
  from generate_series(p_de, p_ate) g
  cross join lateral carga.plano(g) p;

  create temp table if not exists carga_vida (v bigint primary key, t bigint, j integer) on commit drop;
  truncate carga_vida;
  insert into carga_vida
  select t.t * 4 + j, t.t, j from carga_tit t cross join lateral generate_series(0, t.vidas - 1) j;
  select count(*) into v_vidas from carga_vida;

  -- Faturas: m = 0 é o mês corrente; 90% pagas no mês corrente, 97% nos anteriores.
  create temp table if not exists carga_fat (
    n bigint primary key, t bigint, m integer, numero integer, due date, cents integer, pago boolean
  ) on commit drop;
  truncate carga_fat;
  insert into carga_fat
  select t.t * 24 + m, t.t, m, p_meses - m, current_date - 30 * m - t.dia, t.cents,
         case when m = 0 then t.t % 10 <> 0 else t.t % 33 <> 0 end
  from carga_tit t cross join lateral generate_series(0, p_meses - 1) m;

  -- Pessoas: login, perfil, papel, identidade, lead (cliente) e vínculo.
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, phone, phone_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change
  )
  select '00000000-0000-0000-0000-000000000000', carga.id(2, v.v), 'authenticated', 'authenticated',
         'carga' || v.v || '@eva-homolog.test', v_pw, now(), carga.fone(v.v), now(),
         '{"provider":"email","providers":["email"],"eva_carga":true}'::jsonb,
         jsonb_build_object('full_name', 'Paciente Carga ' || v.v || ' (teste)'), now(), now(), '', '', '', ''
  from carga_vida v
  on conflict (id) do nothing;

  insert into public.profiles (id, name, email, active)
  select carga.id(2, v.v), 'Paciente Carga ' || v.v || ' (teste)', 'carga' || v.v || '@eva-homolog.test', true
  from carga_vida v on conflict (id) do nothing;

  insert into public.user_roles (user_id, role)
  select carga.id(2, v.v), 'client' from carga_vida v on conflict (user_id, role) do nothing;

  insert into public.eva_identity_profiles (user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source)
  select carga.id(2, v.v), 'Paciente Carga ' || v.v || ' (teste)', 'carga' || v.v || '@eva-homolog.test',
         carga.fone(v.v), carga.cpf(v.v), 'client', 'active', 'carga-licitacao'
  from carga_vida v on conflict (user_id) do nothing;

  insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status, routed_product_id, erp_sync_status)
  select carga.id(1, v.v), v_mm_empresa, v_pipe, v_stage, 'Paciente Carga ' || v.v || ' (teste)', carga.fone(v.v),
         'converted', v_mm, 'not_sent'
  from carga_vida v on conflict (id) do nothing;

  insert into public.crm_lead_identities (id, empresa_id, lead_id, kind, canonical_value, display_value)
  select carga.id(16, v.v), v_mm_empresa, carga.id(1, v.v), 'phone', carga.fone(v.v), carga.fone(v.v)
  from carga_vida v on conflict do nothing;

  insert into public.eva_client_auth_links (id, empresa_id, client_id, user_id, status)
  select carga.id(15, v.v), v_mm_empresa, carga.id(1, v.v), carga.id(2, v.v), 'ACTIVE'
  from carga_vida v on conflict do nothing;

  if v_terms.version_id is not null then
    insert into private.eva_patient_terms_acceptances (user_id, version_id, content_sha256)
    select carga.id(2, v.v), v_terms.version_id, v_terms.content_sha256 from carga_vida v
    on conflict do nothing;
  end if;

  -- Titular: cliente financeiro e contrato (formato do checkout do portal).
  insert into public.eva_finance_customers (id, empresa_id, person_kind, legal_name, document, email, phone, status, legacy_source, legacy_id, source_lead_id)
  select carga.id(3, t.t), v_mm_empresa, 'person', 'Paciente Carga ' || t.t * 4 || ' (teste)', carga.cpf(t.t * 4),
         'carga' || t.t * 4 || '@eva-homolog.test', carga.fone(t.t * 4), 'active', 'eva_patient_plan',
         carga.id(2, t.t * 4)::text, carga.id(1, t.t * 4)
  from carga_tit t on conflict do nothing;

  insert into public.eva_finance_contracts (
    id, empresa_id, customer_id, offer_id, source_lead_id, contract_number, status, starts_at, gross_amount_cents,
    currency, legacy_source, legacy_id, billing_interval, payment_terms, activated_at, commercial_snapshot,
    billing_mode, lives_count, monthly_amount_cents, fidelity_months, fidelity_starts_on, fidelity_ends_on,
    terms_version_id, product_id, created_at
  )
  select carga.id(4, t.t), v_mm_empresa, carga.id(3, t.t),
         ('e7a00100-0000-4000-8000-' || lpad(t.offer_n::text, 12, '0'))::uuid, carga.id(1, t.t * 4),
         'EVA-PATIENT-' || carga.id(4, t.t), 'active', s.starts, t.cents, 'BRL', 'eva_patient_plan',
         carga.id(10, t.t)::text, 'monthly', 'recurring', s.starts::timestamptz,
         jsonb_build_object(
           'leadId', carga.id(1, t.t * 4), 'customerId', carga.id(3, t.t), 'quantity', 1,
           'offer', jsonb_build_object('id', ('e7a00100-0000-4000-8000-' || lpad(t.offer_n::text, 12, '0'))::uuid,
                                       'sale_product_id', v_mm, 'billing_interval', 'monthly', 'product_key', 'mobimedical'),
           'patientPlan', jsonb_build_object('planCode', t.code, 'totalLives', t.vidas, 'dependentSlots', t.vidas - 1,
                                             'catalogVersion', 'mobimedical-20261007-v2', 'consent', 'native-patient-portal-plan-v1')),
         'PREPAID', t.vidas, t.cents, 12, s.starts, (s.starts + interval '12 months')::date,
         v_terms.version_id, v_mm, s.starts::timestamptz
  from carga_tit t
  cross join lateral (select current_date - 30 * (p_meses - 1) - t.dia as starts) s
  on conflict do nothing;

  insert into public.eva_finance_installments (id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, external_charge_id, legacy_source, legacy_id, created_at)
  select carga.id(5, f.n), v_mm_empresa, carga.id(4, f.t), f.numero, f.due, f.cents,
         case when f.pago then 'paid' when f.m = 0 then 'pending' else 'overdue' end,
         'pay_carga_' || f.n, 'eva_patient_plan', carga.id(10, f.t) || ':' || f.numero, f.due::timestamptz
  from carga_fat f on conflict do nothing;

  insert into public.eva_finance_payments (id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at, raw_event_id, payment_url, created_at)
  -- Só faturas pagas: como no checkout real, a fatura em aberto não tem linha de
  -- pagamento (ela nasce quando o webhook do Asaas confirma).
  select carga.id(6, f.n), v_mm_empresa, carga.id(5, f.n), 'asaas', 'pay_carga_' || f.n,
         'confirmed', f.cents, f.due::timestamptz, 'evt_carga_' || f.n, null, f.due::timestamptz
  from carga_fat f where f.pago on conflict do nothing;

  insert into public.eva_finance_receivables (id, empresa_id, payment_id, source_contract_id, gross_amount_cents, tax_amount_cents, provider_fee_amount_cents, net_amount_cents, status, available_at, created_at)
  select carga.id(7, f.n), v_mm_empresa, carga.id(6, f.n), carga.id(4, f.t), f.cents, 0, 0, f.cents, 'available',
         f.due::timestamptz, f.due::timestamptz
  from carga_fat f where f.pago on conflict do nothing;

  insert into private.eva_finance_asaas_payment_correlations (id, empresa_id, account_ref, provider_payment_id, external_reference, installment_id, product_id, beneficiary_client_id, entitlement_type, valid_until, source_contract_id, expected_amount_cents, created_at)
  select carga.id(9, f.n), v_mm_empresa, v_account, 'pay_carga_' || f.n,
         'eva_sale:' || carga.id(4, f.t) || ':' || carga.id(5, f.n), carga.id(5, f.n), v_mm, carga.id(1, f.t * 4),
         'PA', f.due + interval '30 days', carga.id(4, f.t), f.cents, f.due::timestamptz
  from carga_fat f on conflict do nothing;

  insert into private.eva_finance_asaas_event_inbox (id, empresa_id, account_ref, event_id, normalized_event, status, received_at, processed_at, processing_attempts)
  select carga.id(8, f.n), v_mm_empresa, v_account, 'evt_carga_' || f.n,
         jsonb_build_object('eventType', 'PAYMENT_RECEIVED', 'category', 'RECEIVED', 'paymentStatus', 'RECEIVED',
                            'paymentId', 'pay_carga_' || f.n, 'grossAmountCents', f.cents, 'netAmountCents', f.cents,
                            'externalReference', 'eva_sale:' || carga.id(4, f.t) || ':' || carga.id(5, f.n),
                            'paymentDate', f.due::text),
         'PROCESSED', f.due::timestamptz, f.due::timestamptz, 1
  from carga_fat f where f.pago on conflict do nothing;

  insert into public.eva_commands (id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key, payload, status, required_capability, risk_class, external_effect, dry_run, reason_code, result, actor_user_id, created_at)
  select carga.id(10, t.t), v_mm_empresa, v_mm, 'patient.plan.prepare', 'finance.contract', carga.id(4, t.t),
         'patient-plan:' || carga.id(2, t.t * 4) || ':' || carga.id(10, t.t),
         jsonb_build_object('actorId', carga.id(2, t.t * 4), 'planCode', t.code), 'EXECUTED', 'patient.plan.self',
         'HIGH', false, false, 'FINANCE_CONTROL',
         jsonb_build_object('status', 'DRAFT_PREPARED', 'contractId', carga.id(4, t.t), 'productCode', 'MOBIMEDICAL'),
         carga.id(2, t.t * 4), now()
  from carga_tit t on conflict do nothing;

  insert into private.eva_finance_accepted_sale_checkout_intents (id, empresa_id, contract_id, installment_id, product_id, actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, account_ref, provider_customer_id, provider_payment_id, checkout_url, status, created_at)
  select carga.id(10, f.t), v_mm_empresa, carga.id(4, f.t), carga.id(5, f.n), v_mm, carga.id(2, f.t * 4), carga.id(10, f.t),
         'patient-plan-checkout:' || carga.id(4, f.t), encode(extensions.digest('carga-' || f.t, 'sha256'), 'hex'),
         'eva_sale:' || carga.id(4, f.t) || ':' || carga.id(5, f.n), v_account, 'cus_carga_' || f.t, 'pay_carga_' || f.n,
         'https://www.asaas.com/i/pay_carga_' || f.n, 'CREATED', f.due::timestamptz
  from carga_fat f where f.numero = 1 on conflict do nothing;

  -- Dependentes: vaga reivindicada, vínculo DEPENDENT.
  insert into private.eva_patient_plan_slots (id, contract_id, empresa_id, product_id, holder_client_id, slot_no, cpf_sha256, claimed_user_id, beneficiary_client_id)
  select carga.id(11, v.v), carga.id(4, v.t), v_mm_empresa, v_mm, carga.id(1, v.t * 4), v.j,
         encode(extensions.digest(carga.cpf(v.v), 'sha256'), 'hex'), carga.id(2, v.v), carga.id(1, v.v)
  from carga_vida v where v.j > 0 on conflict do nothing;

  insert into public.eva_client_relationships (id, empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type, status, metadata, created_by)
  select carga.id(12, v.v), v_mm_empresa, v_mm, carga.id(1, v.t * 4), carga.id(1, v.v), 'DEPENDENT', 'ACTIVE',
         jsonb_build_object('patientPlanContractId', carga.id(4, v.t)), carga.id(2, v.v)
  from carga_vida v where v.j > 0 on conflict do nothing;

  -- Cobertura clínica (PA) do mês corrente para cada vida com fatura paga.
  -- Titular: 'asaas:<pagamento>'; dependente: 'patient-plan:<pai>:<vaga>' (como o worker real).
  insert into public.eva_clinic_entitlements (id, empresa_id, product_id, client_id, entitlement_type, status, valid_from, valid_until, source_ref, metadata)
  select carga.id(13, v.v), v_mm_empresa, v_mm, carga.id(1, v.v), 'PA', 'ACTIVE', f.due::timestamptz,
         f.due::timestamptz + interval '1 month',
         case when v.j = 0 then 'asaas:' || carga.id(6, f.n)
              else 'patient-plan:' || carga.id(13, v.t * 4) || ':' || carga.id(11, v.v) end,
         case when v.j = 0
              then jsonb_build_object('source', 'asaas_payment_inbox', 'contractId', carga.id(4, v.t), 'paymentId', carga.id(6, f.n))
              else jsonb_build_object('parentEntitlementId', carga.id(13, v.t * 4), 'patientPlanContractId', carga.id(4, v.t)) end
  from carga_vida v join carga_fat f on f.t = v.t and f.m = 0 and f.pago
  on conflict do nothing;

  insert into private.eva_clinic_received_entitlements (entitlement_id, payment_id, inbox_id)
  select carga.id(13, v.v), carga.id(6, f.n), carga.id(8, f.n)
  from carga_vida v join carga_fat f on f.t = v.t and f.m = 0 and f.pago
  on conflict do nothing;

  foreach v_t in array v_tabelas loop
    execute format('alter table %s enable trigger user', v_t);
  end loop;

  return jsonb_build_object('de', p_de, 'ate', p_ate, 'titulares', p_ate - p_de + 1, 'vidas', v_vidas,
                            'faturas', (select count(*) from carga_fat),
                            'segundos', round(extract(epoch from clock_timestamp() - v_inicio)::numeric, 1));
end;
$$;

revoke all on function carga.gerar(bigint, bigint, integer) from public, anon, authenticated, service_role;

-- Sessões nativas do portal para as vidas dos titulares de..ate: conta do
-- portal, aparelho confiável e sessão do Auth. Assim as RPCs do portal passam
-- pelo mesmo portão (eva_patient_auth_session_allowed) que o paciente real.
-- A prova do aparelho de cada vida é carga.prova(v) (só para os testes).
create or replace function carga.prova(p_v bigint)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest('carga-proof-' || p_v, 'sha256'), 'hex')
$$;

create or replace function carga.sessoes(p_de bigint, p_ate bigint)
returns jsonb
language plpgsql
set search_path = ''
set statement_timeout = '0'
as $$
declare
  v_mm_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_n bigint;
begin
  perform carga.assert_homolog();
  if p_de < 1 or p_ate < p_de or p_ate - p_de >= 100000 then
    raise exception 'carga.sessoes: lote inválido (de=%, ate=%)', p_de, p_ate;
  end if;
  alter table private.eva_patient_auth_accounts disable trigger user;
  alter table private.eva_patient_auth_devices disable trigger user;

  create temp table if not exists carga_sv (v bigint primary key) on commit drop;
  truncate carga_sv;
  insert into carga_sv
  select g * 4 + j from generate_series(p_de, p_ate) g
  cross join lateral carga.plano(g) p cross join lateral generate_series(0, p.vidas - 1) j;
  select count(*) into v_n from carga_sv;

  insert into private.eva_patient_auth_accounts (user_id, empresa_id, pin_version, native_credential_version)
  select carga.id(2, s.v), v_mm_empresa, 1, 1 from carga_sv s on conflict do nothing;

  insert into auth.sessions (id, user_id, created_at, updated_at, aal, not_after)
  select carga.id(17, s.v), carga.id(2, s.v), now(), now(), 'aal1', now() + interval '30 days'
  from carga_sv s on conflict do nothing;

  insert into private.eva_patient_auth_devices (token_hash, user_id, native_session_id, proof_hash, unlocked_until, expires_at)
  select encode(extensions.digest('carga-device-' || s.v, 'sha256'), 'hex'), carga.id(2, s.v), carga.id(17, s.v),
         encode(extensions.digest(carga.prova(s.v), 'sha256'), 'hex'), now() + interval '30 days', now() + interval '30 days'
  from carga_sv s on conflict do nothing;

  alter table private.eva_patient_auth_accounts enable trigger user;
  alter table private.eva_patient_auth_devices enable trigger user;
  return jsonb_build_object('vidas', v_n);
end;
$$;

revoke all on function carga.sessoes(bigint, bigint) from public, anon, authenticated, service_role;
