begin;
create extension if not exists pgtap with schema extensions;
select plan(28);

select has_table('private', 'eva_sales_proposals', 'proposal table exists');
select has_table('private', 'eva_sales_proposal_price_tiers', 'price tier table exists');
select ok(not has_table_privilege('authenticated', 'private.eva_sales_proposals', 'SELECT'),
  'browser cannot read proposals directly');
select ok(not has_table_privilege('authenticated', 'private.eva_sales_proposal_price_tiers', 'SELECT'),
  'browser cannot read the price table directly');
select ok(not has_function_privilege('anon', 'public.eva_seller_proposal_save(uuid,jsonb)', 'EXECUTE'),
  'anon cannot save proposals');
select ok(not has_function_privilege('authenticated', 'private.eva_sales_proposal_mark_accepted(uuid,uuid)', 'EXECUTE'),
  'browser cannot accept a proposal through the contract hook');

set local session_replication_role = replica;
insert into auth.users(id) values
('00000000-0000-0000-0000-000000003002'),
('00000000-0000-0000-0000-000000003003');
insert into public.crm_empresas(id, name, slug, active) values
('00000000-0000-0000-0000-000000003001', 'Proposal Test', 'proposal-test', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
('00000000-0000-0000-0000-000000003001', '00000000-0000-0000-0000-000000003002', 'seller', true),
('00000000-0000-0000-0000-000000003001', '00000000-0000-0000-0000-000000003003', 'seller', true);
insert into public.user_roles(user_id, role) values
('00000000-0000-0000-0000-000000003002', 'seller'::public.app_role),
('00000000-0000-0000-0000-000000003003', 'seller'::public.app_role);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
('00000000-0000-0000-0000-000000003010', 'Proposal Pipeline', '00000000-0000-0000-0000-000000003002', 0,
 '00000000-0000-0000-0000-000000003001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
('00000000-0000-0000-0000-000000003011', '00000000-0000-0000-0000-000000003010', 'Novo', 0, '#64748b',
 '00000000-0000-0000-0000-000000003001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
('00000000-0000-0000-0000-000000003020', '00000000-0000-0000-0000-000000003001', '00000000-0000-0000-0000-000000003010',
 '00000000-0000-0000-0000-000000003011', 'Lead PF', '00000000-0000-0000-0000-000000003002', 'active'),
('00000000-0000-0000-0000-000000003021', '00000000-0000-0000-0000-000000003001', '00000000-0000-0000-0000-000000003010',
 '00000000-0000-0000-0000-000000003011', 'Lead Empresa', '00000000-0000-0000-0000-000000003002', 'active');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
('00000000-0000-0000-0000-000000003001', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003001', 'PERSON', 'FAMILY', 3, 3, 8990, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 1, 4, 3990, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 26, 50, 2190, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 1001, null, 990, 'test', date '2026-10-15');

-- Faturado autorizado por um C-Level para este CNPJ (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('00000000-0000-0000-0000-000000003001','11222333000181','Empresa Teste','APPROVED','CT-fixture',50,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003002', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003002","role":"authenticated"}', true);

select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 10)->>'monthlyAmountCents')::bigint,
  24900::bigint,
  '10 vidas quote at the 5-25 tier (24,90 x 10)'
);
select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003001', 'COMPANY', 'COMPANY_LIVES', 1200)->>'unitAmountCents')::integer,
  990,
  'more than 1000 lives uses the open-ended tier'
);

select is(
  public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003020', 'customerKind', 'PERSON', 'planCode', 'FAMILY',
    'holderCpf', '529.982.247-25', 'send', true))->>'status',
  'SENT',
  'seller sends a PF Familiar proposal on an own lead'
);
select is(
  (select monthly_amount_cents from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003020'),
  8990::bigint,
  'the server prices the plan, the browser never does'
);
select is(
  (select lives from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003020'),
  3,
  'Familiar is titular + 2 pessoas'
);

select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003020', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725', 'monthlyAmountCents', 100))$$,
  '22023', 'sales_proposal_unknown_fields', 'a browser-sent price is refused');
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003020', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725', 'billingMode', 'POSTPAID'))$$,
  '22023', 'sales_proposal_billing_mode_invalid', 'post-paid is only for companies');

select is(
  (public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003020', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725', 'send', true))->>'revision')::integer,
  2,
  'saving again replaces the open proposal'
);
select is(
  (select count(*)::integer from private.eva_sales_proposals
   where lead_id = '00000000-0000-0000-0000-000000003020' and status in ('DRAFT', 'SENT', 'ACCEPTED')),
  1,
  'one open proposal per lead'
);

select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003021', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 30, 'holderCpf', '52998224725', 'companyCnpj', '11222333000180', 'companyLegalName', 'Empresa Teste'))$$,
  '22023', 'sales_proposal_company_cnpj_invalid', 'an invalid CNPJ is refused');

-- 20261023110200: the legal name follows the portal checkout (3 to 180, no control character).
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003021', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 30, 'holderCpf', '52998224725', 'companyCnpj', '11222333000181', 'companyLegalName', 'AB'))$$,
  '22023', 'sales_proposal_company_name_required', 'a 2-character legal name is refused like the checkout');
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003021', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 30, 'holderCpf', '52998224725', 'companyCnpj', '11222333000181', 'companyLegalName', repeat('A', 181)))$$,
  '22023', 'sales_proposal_company_name_required', 'a 181-character legal name is refused like the checkout');
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003021', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 30, 'holderCpf', '52998224725', 'companyCnpj', '11222333000181', 'companyLegalName', 'Empresa'||chr(9)||'Teste'))$$,
  '22023', 'sales_proposal_company_name_required', 'a legal name with a control character is refused');

select is(
  (public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003021', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 30, 'billingMode', 'POSTPAID', 'nr1Interest', true, 'holderCpf', '52998224725',
    'companyCnpj', '11.222.333/0001-81', 'companyLegalName', 'Empresa Teste', 'send', true))->>'monthlyAmountCents')::bigint,
  65700::bigint,
  'a 30-vidas post-paid company proposal is priced at the 26-50 tier'
);
select is(
  (select nr1_interest from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003021'),
  true,
  'NR-1 is recorded only as interest'
);
select is(
  (select unit_amount_cents from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003021'),
  2190,
  'NR-1 interest does not change the price'
);
select ok(
  position('52998224725' in public.eva_seller_proposals_for_lead(
    '00000000-0000-0000-0000-000000003001', '00000000-0000-0000-0000-000000003020')::text) = 0,
  'the lead listing masks the CPF'
);

select throws_ok(
  $$select private.eva_sales_proposal_mark_accepted(
    (select id from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003021'),
    gen_random_uuid())$$,
  '42501', 'sales_proposal_unavailable', 'acceptance requires an existing contract of the same company');

select throws_ok(
  $$select public.eva_patient_sales_proposals()$$,
  '42501', null, 'the patient read requires a native patient session');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003003', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003003","role":"authenticated"}', true);
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003001', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003020', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725'))$$,
  '42501', 'sales_proposal_lead_not_found', 'another seller cannot propose on a lead that is not theirs');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003002', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003002","role":"authenticated"}', true);
select is(
  public.eva_seller_proposal_cancel('00000000-0000-0000-0000-000000003001',
    (select id from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003020'))->>'status',
  'CANCELLED',
  'the seller can withdraw a sent proposal'
);

select is(
  jsonb_array_length(public.eva_seller_my_proposals('00000000-0000-0000-0000-000000003001')),
  2,
  'Minhas vendas lists only the caller own proposals'
);

select * from finish();
rollback;
