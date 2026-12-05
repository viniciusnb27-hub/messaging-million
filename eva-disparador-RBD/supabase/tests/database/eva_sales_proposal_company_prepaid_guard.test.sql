begin;
create extension if not exists pgtap with schema extensions;
select plan(4);

select has_trigger('private', 'eva_sales_proposals', 'eva_sales_proposal_company_prepaid_guard',
  'company prepaid guard trigger exists');

set local session_replication_role = replica;
insert into auth.users(id) values ('00000000-0000-0000-0000-000000003102');
insert into public.crm_empresas(id, name, slug, active) values
('00000000-0000-0000-0000-000000003101', 'Prepaid Guard Test', 'prepaid-guard-test', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
('00000000-0000-0000-0000-000000003101', '00000000-0000-0000-0000-000000003102', 'seller', true);
insert into public.user_roles(user_id, role) values
('00000000-0000-0000-0000-000000003102', 'seller'::public.app_role);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
('00000000-0000-0000-0000-000000003110', 'Guard Pipeline', '00000000-0000-0000-0000-000000003102', 0,
 '00000000-0000-0000-0000-000000003101');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
('00000000-0000-0000-0000-000000003111', '00000000-0000-0000-0000-000000003110', 'Novo', 0, '#64748b',
 '00000000-0000-0000-0000-000000003101');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
('00000000-0000-0000-0000-000000003120', '00000000-0000-0000-0000-000000003101', '00000000-0000-0000-0000-000000003110',
 '00000000-0000-0000-0000-000000003111', 'Lead Empresa', '00000000-0000-0000-0000-000000003102', 'active');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
('00000000-0000-0000-0000-000000003101', 'COMPANY', 'COMPANY_LIVES', 1, 4, 3990, 'test', date '2026-10-15'),
('00000000-0000-0000-0000-000000003101', 'COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'test', date '2026-10-15');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003102', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003102","role":"authenticated"}', true);

select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003101', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003120', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 10, 'billingMode', 'PREPAID', 'holderCpf', '52998224725',
    'companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Teste'))$$,
  '22023', 'sales_proposal_prepaid_company_unavailable',
  'a 10-vidas company is never proposed as prepaid PIX');

select is(
  public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003101', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003120', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 4, 'billingMode', 'PREPAID', 'holderCpf', '52998224725',
    'companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Teste'))->>'billingMode',
  'PREPAID',
  'a 4-vidas company can still pay by PIX (portal catalog)');

select is(
  public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003101', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003120', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 10, 'billingMode', 'POSTPAID', 'holderCpf', '52998224725',
    'companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Teste'))->>'billingMode',
  'POSTPAID',
  'a 10-vidas company is proposed by monthly invoice');

select * from finish();
rollback;
