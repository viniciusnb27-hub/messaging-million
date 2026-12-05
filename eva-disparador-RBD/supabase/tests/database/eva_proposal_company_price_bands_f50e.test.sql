-- Trem 50 / F50-E: preço da Empresa na proposta segue a queda da pessoa física (dono, 29/10).
-- O servidor calcula pela tabela (dado), recusa valor mandado pelo navegador, não deixa vida fora da
-- tabela vigente cair numa faixa antiga, e nada muda em proposta aceita ou contrato que já existe.
-- Flag eva.proposta_empresa_preco_faixa desligada = comportamento de hoje (PIX de 2 vidas a 39,90 por
-- vida); ligada = regra nova. Sintético; tudo é revertido no fim.
begin;
create extension if not exists pgtap with schema extensions;
select plan(32);

set local session_replication_role = replica;
insert into auth.users(id) values ('00000000-0000-0000-0000-000000003902');
insert into public.crm_empresas(id, name, slug, active) values
  ('00000000-0000-0000-0000-000000003901', 'Empresa Preco Test', 'empresa-preco-test', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('00000000-0000-0000-0000-000000003901', '00000000-0000-0000-0000-000000003902', 'seller', true);
insert into public.user_roles(user_id, role) values
  ('00000000-0000-0000-0000-000000003902', 'seller'::public.app_role);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('00000000-0000-0000-0000-000000003910', 'Empresa Pipeline', '00000000-0000-0000-0000-000000003902', 0,
   '00000000-0000-0000-0000-000000003901');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('00000000-0000-0000-0000-000000003911', '00000000-0000-0000-0000-000000003910', 'Novo', 0, '#64748b',
   '00000000-0000-0000-0000-000000003901');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
  ('00000000-0000-0000-0000-000000003920', '00000000-0000-0000-0000-000000003901', '00000000-0000-0000-0000-000000003910',
   '00000000-0000-0000-0000-000000003911', 'Lead Empresa Antiga', '00000000-0000-0000-0000-000000003902', 'active'),
  ('00000000-0000-0000-0000-000000003921', '00000000-0000-0000-0000-000000003901', '00000000-0000-0000-0000-000000003910',
   '00000000-0000-0000-0000-000000003911', 'Lead Empresa Nova', '00000000-0000-0000-0000-000000003902', 'active');
-- Cliente que já paga: contrato PIX de 4 vidas a 39,90 por vida (R$ 159,60).
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id) values
  ('00000000-0000-0000-0000-000000003930', '00000000-0000-0000-0000-000000003901', 'company', 'Empresa Antiga',
   '11222333000181', 'f50e-fixture', 'c1');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  billing_interval, billing_mode, lives_count, monthly_amount_cents, legacy_source, legacy_id) values
  ('00000000-0000-0000-0000-000000003931', '00000000-0000-0000-0000-000000003901', '00000000-0000-0000-0000-000000003930',
   'f50e-1', 'active', 15960, 'monthly', 'PREPAID', 4, 15960, 'f50e-fixture', 'k1');
set local session_replication_role = origin;

-- Tabela antiga (39,90 por vida até 4; faixas por vida depois), vigente desde 15/10.
insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
  ('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 1, 4, 3990, 'test', date '2026-10-15'),
  ('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'test', date '2026-10-15'),
  ('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 26, 50, 2190, 'test', date '2026-10-15'),
  ('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 51, 500, 1990, 'test', date '2026-10-15');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003902', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003902","role":"authenticated"}', true);

-- Proposta antiga: 4 vidas no PIX a R$ 159,60, aceita e ligada ao contrato que já existe.
select is(
  (public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003920', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 4, 'billingMode', 'PREPAID', 'holderCpf', '52998224725', 'companyCnpj', '11222333000181',
    'companyLegalName', 'Empresa Antiga', 'send', true))->>'monthlyAmountCents')::bigint,
  15960::bigint, 'antes da tabela nova, 4 vidas = R$ 159,60');
select is(
  (select status from private.eva_sales_proposal_mark_accepted(
    (select id from private.eva_sales_proposals where lead_id = '00000000-0000-0000-0000-000000003920'),
    '00000000-0000-0000-0000-000000003931')),
  'ACCEPTED', 'a proposta antiga foi aceita');

-- Tabela do dono (a mesma que a migration grava para a MobiMedical), vigente hoje.
select private.eva_sales_proposal_company_bands_apply('00000000-0000-0000-0000-000000003901',
  array[3990, 5990, 8990, 10890, 12790], 1990, 50, current_date, 'test');

-- Flag eva.proposta_empresa_preco_faixa DESLIGADA (padrão): tudo como hoje, faixas novas ignoradas.
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 2)->>'monthlyAmountCents')::bigint,
  7980::bigint, 'flag desligada: 2 vidas = 2 x R$ 39,90');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 4)->>'monthlyAmountCents')::bigint,
  15960::bigint, 'flag desligada: 4 vidas = R$ 159,60');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 10)->>'monthlyAmountCents')::bigint,
  24900::bigint, 'flag desligada: 10 vidas pela faixa antiga (R$ 24,90 por vida)');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 60)->>'monthlyAmountCents')::bigint,
  119400::bigint, 'flag desligada: sem o máximo novo de 50 vidas');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 2)->>'prepaidAvailable')::boolean,
  true, 'flag desligada: PIX liberado com 2 vidas');
select is(
  (public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003921', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 2, 'billingMode', 'PREPAID', 'holderCpf', '11144477735', 'companyCnpj', '11444777000161',
    'companyLegalName', 'Empresa Nova'))->>'billingMode'),
  'PREPAID', 'flag desligada: proposta PIX de 2 vidas é gravada');
select is(
  (select monthly_amount_cents::text || '/' || billing_mode from private.eva_sales_proposals
    where lead_id = '00000000-0000-0000-0000-000000003921'),
  '7980/PREPAID', 'flag desligada: gravada a R$ 79,80 no PIX');
select is(
  (public.eva_sales_proposal_company_price_table('00000000-0000-0000-0000-000000003901')->>'enabled')::boolean,
  false, 'flag desligada: a Tabela de preços segue o catálogo de hoje');

-- Flag LIGADA para a empresa de teste: vale a regra nova.
insert into private.eva_feature_flag_overrides(flag_key, empresa_id, enabled)
values ('eva.proposta_empresa_preco_faixa', '00000000-0000-0000-0000-000000003901', true);

select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 1)->>'monthlyAmountCents')::bigint,
  3990::bigint, '1 vida = R$ 39,90');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 4)->>'monthlyAmountCents')::bigint,
  10890::bigint, '4 vidas = R$ 108,90');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 5)->>'monthlyAmountCents')::bigint,
  12790::bigint, '5 vidas = R$ 127,90');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 6)->>'monthlyAmountCents')::bigint,
  14780::bigint, '6 vidas = R$ 147,80');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 10)->>'monthlyAmountCents')::bigint,
  22740::bigint, '10 vidas = R$ 227,40');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 10)->>'maxLives')::integer,
  50, 'o máximo de vidas vem da tabela (50)');
select throws_ok(
  $$select public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 51)$$,
  '22023', 'sales_proposal_company_lives_exceeded', 'acima do máximo é recusado (não cai na faixa antiga de 51+)');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 1)->>'prepaidAvailable')::boolean,
  true, '1 vida tem o preço do catálogo COMPANY_1 do portal: PIX liberado');
-- 20261031260000 (F52-E): o catálogo COMPANY_2..4 segue a mesma flag, então 4 vidas tem PIX; 5 não.
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 4)->>'prepaidAvailable')::boolean,
  true, '4 vidas tem o preço do catálogo COMPANY_4 novo: PIX liberado');
select is((public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003901', 'COMPANY', 'COMPANY_LIVES', 5)->>'prepaidAvailable')::boolean,
  false, '5 vidas não tem plano no catálogo: sem PIX');

-- Navegador mandando valor: recusado; o valor gravado é o do servidor.
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003921', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 6, 'billingMode', 'POSTPAID', 'holderCpf', '11144477735', 'companyCnpj', '11444777000161',
    'companyLegalName', 'Empresa Nova', 'monthlyAmountCents', 100))$$,
  '22023', 'sales_proposal_unknown_fields', 'valor mandado pelo navegador é recusado');
select is(
  public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003921', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 6, 'billingMode', 'POSTPAID', 'holderCpf', '11144477735', 'companyCnpj', '11444777000161',
    'companyLegalName', 'Empresa Nova'))->>'status',
  'DRAFT', 'proposta Empresa de 6 vidas é gravada');
select is(
  (select monthly_amount_cents::text || '/' || lives::text from private.eva_sales_proposals
    where lead_id = '00000000-0000-0000-0000-000000003921'),
  '14780/6', 'gravada com o valor calculado no servidor (R$ 147,80, 6 vidas)');
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003921', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 5, 'billingMode', 'PREPAID', 'holderCpf', '11144477735', 'companyCnpj', '11444777000161',
    'companyLegalName', 'Empresa Nova'))$$,
  '22023', 'sales_proposal_prepaid_company_unavailable', 'PIX de 5 vidas é recusado (o catálogo do portal vai até 4)');

select is(
  jsonb_array_length(public.eva_sales_proposal_company_price_table('00000000-0000-0000-0000-000000003901')->'bands'),
  5, 'a Tabela de preços da Empresa mostra só a tabela vigente (5 faixas)');
select is(
  (public.eva_sales_proposal_company_price_table('00000000-0000-0000-0000-000000003901')#>>'{bands,4,extraLifeAmountCents}')::integer,
  1990, 'última faixa: + R$ 19,90 por vida');
select throws_ok(
  $$select public.eva_sales_proposal_company_price_save('00000000-0000-0000-0000-000000003901',
    '{"amountsCents":[3990],"extraLifeAmountCents":1990,"maxLives":50,"reason":"teste"}'::jsonb)$$,
  '42501', null, 'só a Diretoria troca a tabela da Empresa');

-- Cliente que já existe: nada mudou.
select is(
  (select monthly_amount_cents::text || '/' || gross_amount_cents::text || '/' || lives_count::text
     from public.eva_finance_contracts where id = '00000000-0000-0000-0000-000000003931'),
  '15960/15960/4', 'o contrato que já existe continua R$ 159,60');
select is(
  (select status || '/' || monthly_amount_cents::text from private.eva_sales_proposals
    where lead_id = '00000000-0000-0000-0000-000000003920'),
  'ACCEPTED/15960', 'a proposta aceita continua no valor antigo');
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003901', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003920', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', 4, 'billingMode', 'POSTPAID', 'holderCpf', '52998224725', 'companyCnpj', '11222333000181',
    'companyLegalName', 'Empresa Antiga'))$$,
  '55000', 'sales_proposal_already_accepted', 'a proposta aceita não é recalculada');
-- Só a cotação oficial (private.eva_sales_proposal_price) e as funções da própria tabela leem a
-- tabela de preços direto: nenhuma cobrança, fatura ou contrato recalcula a partir dela.
reset role;
select is(
  (select array_agg(p.proname::text order by p.proname) from pg_proc p
    where p.prosrc ilike '%eva_sales_proposal_price_tiers%'
      and p.proname not in ('eva_sales_proposal_price', 'eva_sales_proposal_company_bands_apply',
        'eva_sales_proposal_company_price_table', 'eva_sales_proposal_company_price_save')),
  null, 'nenhuma outra função lê a tabela de preços da proposta');
-- Quem precisa do preço chama a cotação oficial do servidor; a lista é fechada (a proposta
-- profissional, 20261031241400, mostra e envia o preço recalculado por ela, nunca pela tabela).
select is(
  (select array_agg(p.proname::text order by p.proname) from pg_proc p
    where p.prosrc ilike '%eva_sales_proposal_price(%'
      and p.proname not in ('eva_sales_proposal_price', 'eva_seller_proposal_quote', 'eva_seller_proposal_save',
        'eva_sales_proposal_content', 'eva_sales_proposal_send')),
  null, 'só a cotação, o salvar e a proposta profissional chamam a cotação oficial');

select * from finish();
rollback;
