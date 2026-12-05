-- Seed da homologação EVA, parte 30: MobiMedical (planos, pacientes,
-- contratos, faturas, dependentes e cancelamento).
--
-- Dois caminhos, como no app:
--   a) Portal do paciente: plano comprado pelas RPCs reais (prepare ->
--      checkout -> evento RECEIVED do Asaas -> worker da caixa). Gera contrato,
--      vagas de dependente, pagamento confirmado e cobertura clínica.
--      Nenhuma chamada sai do banco: o "recibo" do Asaas é fictício.
--   b) CRM/financeiro: clientes PF, MEI e empresa com contratos lançados
--      direto, para mostrar fatura paga, atrasada, em aberto e cancelamento.
--
-- Valores dos planos = catálogo mobimedical-20261007-v2 (o banco recusa
-- outro preço).

do $mm$
declare
  v_matriz uuid;
  v_mm uuid;
  v_clevel uuid := pg_temp.hid(2, 1);
  v_vend uuid := pg_temp.hid(2, 3);
  v_pipe uuid := pg_temp.hid(10, 1);
  v_stage_fechado uuid := pg_temp.hid(11, 4);
  v_agent uuid := pg_temp.hid(41, 1);
  v_plan record;
  v_pac record;
  v_prep jsonb;
  v_claim jsonb;
  v_ctx jsonb;
  v_contract uuid;
  v_dep text;
  i integer;
begin
  v_matriz := pg_temp.empresa_mm();
  select id into strict v_mm from public.eva_products where code = 'MOBIMEDICAL';

  update public.eva_products
     set status = 'active', sales_enabled = true, billing_enabled = true
   where id = v_mm;

  insert into public.eva_product_catalog (product_key, name)
  values ('mobimedical', 'MobiMedical')
  on conflict do nothing;

  -- O checkout do banco só aceita gateway "live". Na homologação, "live"
  -- quer dizer a conta Asaas configurada nas Edge Functions da homologação
  -- (sandbox). Nada aqui chama o Asaas.
  insert into public.eva_finance_settings (empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
  values (v_matriz, 'asaas', 'live', 0)
  on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'live';

  -- Configuração clínica (LSX) apontando para endereço inválido.
  insert into public.eva_clinic_product_config (empresa_id, product_id, provider_key, enabled, effect_mode, default_agent_id, base_url)
  values (v_matriz, v_mm, 'MOBIMEDICAL', true, 'ACTIVE', v_agent, 'https://lsx-fake.invalid')
  on conflict do nothing;

  -- Catálogo de planos aprovado pelo C-Level (RPC real de aprovação).
  for v_plan in
    select * from (values
      (1, 'INDIVIDUAL', 'MobiMedical Individual', 3990, 'pa_individual'),
      (2, 'DUAL', 'MobiMedical Duplo', 5990, 'pa_duplo'),
      (3, 'FAMILY', 'MobiMedical Familiar', 8990, 'pa_familiar'),
      (4, 'COMPANY_1', 'MobiMedical Empresa 1 vida', 3990, 'pa_empresa_1'),
      (5, 'COMPANY_2', 'MobiMedical Empresa 2 vidas', 7980, 'pa_empresa_2'),
      (6, 'COMPANY_3', 'MobiMedical Empresa 3 vidas', 11970, 'pa_empresa_3'),
      (7, 'COMPANY_4', 'MobiMedical Empresa 4 vidas', 15960, 'pa_empresa_4')
    ) as p(n, code, name, cents, legacy_id)
  loop
    insert into public.eva_finance_offers (
      id, empresa_id, product_key, name, billing_interval, amount_cents, active, legacy_source, legacy_id
    ) values (
      pg_temp.hid(100, v_plan.n), v_matriz, 'mobimedical', v_plan.name, 'monthly',
      -- Empresa: preço do catálogo pela flag eva.proposta_empresa_preco_faixa (20261031260000),
      -- que esta homologação liga (10_empresas_e_equipe liga todas as flags de tela).
      coalesce(private.eva_patient_plan_company_catalog_amount(v_matriz, v_plan.code), v_plan.cents), true,
      'homolog-seed-plan', v_plan.legacy_id
    ) on conflict (id) do nothing;

    if not exists (select 1 from private.eva_patient_plan_offer_terms t where t.offer_id = pg_temp.hid(100, v_plan.n)) then
      perform public.eva_finance_approve_patient_plan_offer(
        v_matriz, v_clevel, pg_temp.hid(100, v_plan.n), v_mm, v_plan.code,
        'homologacao', 'homolog-' || v_plan.code,
        now() - interval '1 day', now() + interval '1 year',
        'homolog-approval-' || v_plan.code, 'Seed da homologação (dados fictícios)'
      );
    end if;
  end loop;

  -- Pacientes fictícios. user = hid(2, 100+n), lead = hid(21, n).
  for v_pac in
    select * from (values
      (1, 'Paula Titular Familiar (teste)'),
      (2, 'Pedro Dependente Familiar (teste)'),
      (3, 'Priscila Dependente Familiar (teste)'),
      (4, 'Daniel Titular Duplo (teste)'),
      (5, 'Débora Dependente Duplo (teste)'),
      (6, 'Igor Individual (teste)'),
      (7, 'Elaine Empresa (teste)'),
      (8, 'Emerson Colaborador (teste)')
    ) as x(n, nome)
  loop
    perform pg_temp.usuario(pg_temp.hid(2, 100 + v_pac.n), format('paciente%s@eva-homolog.test', v_pac.n), v_pac.nome,
                            pg_temp.fone(500 + v_pac.n));
    insert into public.user_roles (user_id, role) values (pg_temp.hid(2, 100 + v_pac.n), 'client')
    on conflict (user_id, role) do nothing;
    insert into public.eva_identity_profiles (user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source)
    values (pg_temp.hid(2, 100 + v_pac.n), v_pac.nome, format('paciente%s@eva-homolog.test', v_pac.n),
            pg_temp.fone(500 + v_pac.n), pg_temp.cpf(500 + v_pac.n), 'client', 'active', 'homolog-seed')
    on conflict (user_id) do update set cpf_digits = excluded.cpf_digits, phone = excluded.phone, eva_role = 'client';
    insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status, routed_product_id)
    values (pg_temp.hid(21, v_pac.n), v_matriz, v_pipe, v_stage_fechado, v_pac.nome, pg_temp.fone(500 + v_pac.n), 'converted', v_mm)
    on conflict (id) do nothing;
    insert into public.eva_client_auth_links (empresa_id, client_id, user_id, status)
    values (v_matriz, pg_temp.hid(21, v_pac.n), pg_temp.hid(2, 100 + v_pac.n), 'ACTIVE')
    on conflict do nothing;
  end loop;

  insert into private.eva_patient_terms_acceptances (user_id, version_id, content_sha256)
  select u.id, v.version_id, v.content_sha256
  from auth.users u
  cross join private.eva_patient_terms_versions v
  where v.version_id = 'portal-paciente-termos-v3'
    and u.id in (select pg_temp.hid(2, 100 + n) from generate_series(1, 8) n)
  on conflict do nothing;

  -- Compras pelo portal: (titular, plano, dependentes, empresa, pago?).
  for v_pac in
    select * from (values
      (1, 'FAMILY', array[2, 3], null::text, null::text, true, 8990),
      (4, 'DUAL', array[5], null, null, false, 5990),
      (6, 'INDIVIDUAL', array[]::integer[], null, null, true, 3990),
      (7, 'COMPANY_2', array[8], pg_temp.cnpj(700), 'Padaria Exemplo Homologação Ltda (fictícia)', true, 7980)
    ) as c(holder, plan_code, deps, cnpj, empresa_nome, pago, cents)
  loop
    if exists (
      select 1 from public.eva_finance_customers c
      where c.empresa_id = v_matriz
        and c.document in (pg_temp.cpf(500 + v_pac.holder), coalesce(v_pac.cnpj, '-'))
    ) then
      continue; -- já semeado: o banco permite um contrato aberto por titular
    end if;

    perform set_config('request.jwt.claim.sub', pg_temp.hid(2, 100 + v_pac.holder)::text, true);
    perform set_config('request.jwt.claim.role', 'authenticated', true);
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', pg_temp.hid(2, 100 + v_pac.holder), 'role', 'authenticated')::text, true);

    v_prep := public.eva_patient_plan_prepare(
      jsonb_strip_nulls(jsonb_build_object(
        'plan_code', v_pac.plan_code,
        'dependent_cpfs', (select coalesce(jsonb_agg(pg_temp.cpf(500 + d)), '[]'::jsonb) from unnest(v_pac.deps) d),
        -- dependente exige celular (20261028520000): celulares fictícios, um por CPF.
        'dependent_phones', (select coalesce(jsonb_agg('1190000' || lpad(d::text, 4, '0')), '[]'::jsonb) from unnest(v_pac.deps) d),
        'idempotency_key', pg_temp.hid(110, v_pac.holder),
        'company', case when v_pac.cnpj is null then null
                        else jsonb_build_object('cnpj', v_pac.cnpj, 'name', v_pac.empresa_nome) end
      ))
    );
    v_contract := (v_prep ->> 'contractId')::uuid;

    perform set_config('request.jwt.claim.role', 'service_role', true);
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    v_claim := public.eva_patient_plan_checkout_command(pg_temp.hid(2, 100 + v_pac.holder), 'claim', v_prep);
    v_ctx := public.eva_patient_plan_checkout_command(pg_temp.hid(2, 100 + v_pac.holder), 'context',
      jsonb_build_object('intentId', v_claim ->> 'intentId'));
    perform public.eva_patient_plan_checkout_command(pg_temp.hid(2, 100 + v_pac.holder), 'finish',
      jsonb_build_object(
        'intentId', v_claim ->> 'intentId',
        'accountRef', 'homolog-asaas-sandbox',
        'providerCustomerId', 'cus_homolog_' || v_pac.holder,
        'providerPaymentId', 'pay_homolog_' || v_pac.holder,
        'paymentUrl', 'https://www.asaas.com/i/pay_homolog_' || v_pac.holder,
        'amountCents', coalesce(private.eva_patient_plan_company_catalog_amount(v_matriz, v_pac.plan_code), v_pac.cents),
        'currency', 'BRL',
        'externalReference', v_ctx ->> 'externalReference'
      ));

    -- Cada dependente assume a própria vaga com o login dele.
    foreach i in array v_pac.deps loop
      perform set_config('request.jwt.claim.sub', pg_temp.hid(2, 100 + i)::text, true);
      perform set_config('request.jwt.claim.role', 'authenticated', true);
      perform set_config('request.jwt.claims',
        jsonb_build_object('sub', pg_temp.hid(2, 100 + i), 'role', 'authenticated')::text, true);
      perform public.eva_patient_plan_claim_dependent();
    end loop;

    perform set_config('request.jwt.claim.role', 'service_role', true);
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

    if v_pac.pago then
      insert into private.eva_finance_asaas_event_inbox (empresa_id, account_ref, event_id, normalized_event)
      values (v_matriz, 'homolog-asaas-sandbox', 'evt_homolog_' || v_pac.holder, jsonb_build_object(
        'eventType', 'PAYMENT_RECEIVED', 'category', 'RECEIVED', 'paymentStatus', 'RECEIVED',
        'paymentId', 'pay_homolog_' || v_pac.holder, 'grossAmountCents', coalesce(private.eva_patient_plan_company_catalog_amount(v_matriz, v_pac.plan_code), v_pac.cents),
        'netAmountCents', coalesce(private.eva_patient_plan_company_catalog_amount(v_matriz, v_pac.plan_code), v_pac.cents),
        'externalReference', v_ctx ->> 'externalReference', 'paymentDate', current_date::text
      ));
    end if;
  end loop;

  perform public.eva_finance_asaas_payment_inbox_process(100);

  perform set_config('request.jwt.claim.sub', '', true);

  -- Clientes do CRM/financeiro lançados direto (PF, MEI e empresa).
  insert into public.eva_finance_customers (id, empresa_id, person_kind, legal_name, document, email, phone, source_lead_id, legacy_source, legacy_id)
  values
    (pg_temp.hid(120, 1), v_matriz, 'person', 'Ana Teste Ribeiro', pg_temp.cpf(601), 'lead1@eva-homolog.test', pg_temp.fone(1), pg_temp.hid(20, 1), 'homolog-seed', 'pf-1'),
    (pg_temp.hid(120, 2), v_matriz, 'company', 'Marcos Exemplo MEI (fictício)', pg_temp.cnpj(601), 'mei@eva-homolog.test', pg_temp.fone(2), pg_temp.hid(20, 2), 'homolog-seed', 'mei-1'),
    (pg_temp.hid(120, 3), v_matriz, 'company', 'Oficina Modelo Homologação Ltda (fictícia)', pg_temp.cnpj(602), 'empresa@eva-homolog.test', pg_temp.fone(4), pg_temp.hid(20, 4), 'homolog-seed', 'pj-1')
  on conflict (id) do nothing;

  -- Contrato ativo com fatura paga, atrasada e em aberto.
  insert into public.eva_finance_contracts (
    id, empresa_id, customer_id, offer_id, source_lead_id, seller_user_id, contract_number, status,
    gross_amount_cents, billing_interval, starts_at, activated_at, legacy_source, legacy_id
  ) values
    (pg_temp.hid(130, 1), v_matriz, pg_temp.hid(120, 1), pg_temp.hid(100, 1), pg_temp.hid(20, 1), v_vend, 'HML-0001', 'active',
     3990, 'monthly', current_date - 60, now() - interval '60 days', 'homolog-seed', 'k1'),
    (pg_temp.hid(130, 2), v_matriz, pg_temp.hid(120, 3), pg_temp.hid(100, 7), pg_temp.hid(20, 4), v_vend, 'HML-0002', 'active',
     15960, 'monthly', current_date - 35, now() - interval '35 days', 'homolog-seed', 'k2')
  on conflict (id) do nothing;

  -- Sem eva_finance_contract_items: no schema do repositório o gatilho
  -- private.eva_finance_validate_contract_scope (20260801010000) cita
  -- new.beneficiary_user_id e quebra qualquer insert nessa tabela. Ver o
  -- plano da homologação, seção de achados.

  insert into public.eva_finance_installments (id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
  values
    (pg_temp.hid(140, 1), v_matriz, pg_temp.hid(130, 1), 1, current_date - 60, 3990, 'paid', 'homolog-seed', 'k1:1'),
    (pg_temp.hid(140, 2), v_matriz, pg_temp.hid(130, 1), 2, current_date - 30, 3990, 'overdue', 'homolog-seed', 'k1:2'),
    (pg_temp.hid(140, 3), v_matriz, pg_temp.hid(130, 1), 3, current_date + 1, 3990, 'pending', 'homolog-seed', 'k1:3'),
    (pg_temp.hid(140, 4), v_matriz, pg_temp.hid(130, 2), 1, current_date - 35, 15960, 'paid', 'homolog-seed', 'k2:1'),
    (pg_temp.hid(140, 5), v_matriz, pg_temp.hid(130, 2), 2, current_date - 5, 15960, 'overdue', 'homolog-seed', 'k2:2')
  on conflict (id) do nothing;

  insert into public.eva_finance_payments (id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at, payment_url)
  values
    (pg_temp.hid(150, 1), v_matriz, pg_temp.hid(140, 1), 'asaas', 'pay_homolog_crm_1', 'confirmed', 3990, now() - interval '60 days', null),
    (pg_temp.hid(150, 3), v_matriz, pg_temp.hid(140, 3), 'asaas', 'pay_homolog_crm_3', 'pending', 3990, null, 'https://www.asaas.com/i/pay_homolog_crm_3'),
    (pg_temp.hid(150, 4), v_matriz, pg_temp.hid(140, 4), 'asaas', 'pay_homolog_crm_4', 'confirmed', 15960, now() - interval '35 days', null)
  on conflict (id) do nothing;

  insert into public.eva_finance_receivables (
    empresa_id, payment_id, source_contract_id, gross_amount_cents, tax_amount_cents, provider_fee_amount_cents,
    net_amount_cents, status, available_at
  )
  select v_matriz, r.payment_id, r.contract_id, r.cents, 0, 0, r.cents, 'available', r.at
  from (values
    (pg_temp.hid(150, 1), pg_temp.hid(130, 1), 3990, now() - interval '60 days'),
    (pg_temp.hid(150, 4), pg_temp.hid(130, 2), 15960, now() - interval '35 days')
  ) as r(payment_id, contract_id, cents, at)
  where not exists (select 1 from public.eva_finance_receivables x where x.payment_id = r.payment_id);

  -- Contrato cancelado (MEI), com o registro de cancelamento sem multa.
  insert into public.eva_finance_contracts (
    id, empresa_id, customer_id, contract_number, status, gross_amount_cents, cancelled_at, cancellation_reason,
    legacy_source, legacy_id
  ) values (
    pg_temp.hid(130, 3), v_matriz, pg_temp.hid(120, 2), 'HML-0003', 'cancelled', 3990, now() - interval '5 days',
    'CUSTOMER_REQUEST', 'homolog-seed', 'k3'
  ) on conflict (id) do nothing;

  insert into private.eva_finance_contract_cancellations (
    empresa_id, contract_id, requested_by_user_id, cancelled_at, access_until, as_of_date, billing_mode,
    months_used, remaining_months, monthly_amount_cents, fine_bps, fine_cents, fine_reason, quote_sha256,
    provider_cancellation_pending
  )
  select v_matriz, pg_temp.hid(130, 3), v_clevel, now() - interval '5 days', now() - interval '5 days', current_date - 5,
         'PREPAID', 1, 0, 3990, 3000, 0, 'NO_FIDELITY', encode(extensions.digest('homolog-k3', 'sha256'), 'hex'), false
  where not exists (
    select 1 from private.eva_finance_contract_cancellations c where c.contract_id = pg_temp.hid(130, 3)
  );

  -- Depois do seed, a integração clínica (LSX) fica desligada. Ligar só com a
  -- LSX de homologação ou fake configurada.
  update public.eva_clinic_product_config
     set enabled = false, effect_mode = 'OFF'
   where empresa_id = v_matriz and product_id = v_mm;
end
$mm$;
