-- Cockpit com os filtros padrão da Diretoria (20261026730100): período, produto, canal e dono.
-- Dados sintéticos; tudo volta no rollback.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície ------------------------------------------------------------------------------
select has_function('public', 'eva_cockpit_snapshot', array['uuid', 'date', 'date', 'uuid', 'text', 'text'],
  'o Cockpit aceita período, produto, canal e dono');
select hasnt_function('public', 'eva_cockpit_snapshot', array['uuid'],
  'a assinatura antiga sai para não ficar ambígua');
select is(
  (select prosecdef from pg_proc
   where oid = 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)'::regprocedure),
  false,
  'o Cockpit continua SECURITY INVOKER (RLS de quem chama)'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)', 'EXECUTE'),
  'só quem está logado abre o Cockpit'
);

-- Fixture: 1 empresa, 2 produtos, 3 contratos pagos hoje (canal/dono diferentes e um sem lead) ----
insert into public.crm_empresas(id, name, slug, active) values
  ('d7310000-0000-4000-8000-0000000000e1', 'Cockpit filtros', 'cockpit-filtros', true);
insert into public.eva_products(id, code, name, status) values
  ('d7310000-0000-4000-8000-0000000000b1', 'PGTAP_COCKPIT_A', 'Produto A', 'active'),
  ('d7310000-0000-4000-8000-0000000000b2', 'PGTAP_COCKPIT_B', 'Produto B', 'active');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id) values
  ('d7310000-0000-4000-8000-0000000000f1', 'd7310000-0000-4000-8000-0000000000e1', 'person', 'Cliente A', 'test', 'cf-1'),
  ('d7310000-0000-4000-8000-0000000000f2', 'd7310000-0000-4000-8000-0000000000e1', 'person', 'Cliente B', 'test', 'cf-2'),
  ('d7310000-0000-4000-8000-0000000000f3', 'd7310000-0000-4000-8000-0000000000e1', 'person', 'Cliente C', 'test', 'cf-3');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
-- Leads de origem (sem FK em eva_lead_attribution; a RLS só importa para quem chama).
insert into public.eva_lead_attribution(lead_id, empresa_id, channel, owner_kind, owner_id, owner,
  generates_commission, commission_beneficiary, commission_rule) values
  ('d7310000-0000-4000-8000-0000000000a1', 'd7310000-0000-4000-8000-0000000000e1', 'ANUNCIO_META', 'EVA_INTERNO', null, 'EVA_INTERNO', false, null, 'SEM_COMISSAO'),
  ('d7310000-0000-4000-8000-0000000000a2', 'd7310000-0000-4000-8000-0000000000e1', 'WHATSAPP', 'VENDEDOR', 'd7310000-0000-4000-8000-0000000000aa',
   'VENDEDOR:d7310000-0000-4000-8000-0000000000aa', true, 'VENDEDOR', 'VENDEDOR_PLANO');
-- source_lead_id tem FK para crm_leads; os leads de origem são só ids para a atribuição.
set local session_replication_role = replica;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  activated_at, product_id, source_lead_id, legacy_source, legacy_id) values
  ('d7310000-0000-4000-8000-0000000000c1', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000f1',
   'CF-1', 'active', 1000, now(), 'd7310000-0000-4000-8000-0000000000b1', 'd7310000-0000-4000-8000-0000000000a1', 'test', 'cf-k1'),
  ('d7310000-0000-4000-8000-0000000000c2', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000f2',
   'CF-2', 'active', 2000, now(), 'd7310000-0000-4000-8000-0000000000b2', 'd7310000-0000-4000-8000-0000000000a2', 'test', 'cf-k2'),
  -- Sem lead de origem e sem product_id: o produto vem da oferta (mesma regra do BI).
  ('d7310000-0000-4000-8000-0000000000c3', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000f3',
   'CF-3', 'active', 4000, now(), null, null, 'test', 'cf-k3');
insert into public.eva_finance_offers(id, empresa_id, name, billing_interval, amount_cents, sale_product_id, legacy_source, legacy_id) values
  ('d7310000-0000-4000-8000-0000000000d1', 'd7310000-0000-4000-8000-0000000000e1', 'Oferta A', 'monthly', 4000,
   'd7310000-0000-4000-8000-0000000000b1', 'test', 'cf-o1');
update public.eva_finance_contracts set offer_id = 'd7310000-0000-4000-8000-0000000000d1'
  where id = 'd7310000-0000-4000-8000-0000000000c3';
set local session_replication_role = origin;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('d7310000-0000-4000-8000-000000000101', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000c1', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 1000, 'paid', 'test', 'cf-i1'),
  ('d7310000-0000-4000-8000-000000000102', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000c2', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 2000, 'paid', 'test', 'cf-i2'),
  ('d7310000-0000-4000-8000-000000000103', 'd7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-0000000000c3', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 4000, 'paid', 'test', 'cf-i3');
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('d7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-000000000101', 'asaas', 'cf-p1', 'confirmed', 1000, now()),
  ('d7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-000000000102', 'asaas', 'cf-p2', 'confirmed', 2000, now()),
  ('d7310000-0000-4000-8000-0000000000e1', 'd7310000-0000-4000-8000-000000000103', 'asaas', 'cf-p3', 'confirmed', 4000, now());

-- Sem filtro: igual ao Cockpit de antes ---------------------------------------------------
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1') #>> '{sales,month_cents}',
  '7000',
  'sem filtro soma as 3 vendas do mês'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1') #>> '{funnel,days}',
  '7',
  'sem período o funil olha os últimos 7 dias'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1') #>> '{funnel,pix_paid}',
  '3',
  'sem filtro os 3 PIX pagos entram no funil'
);

-- Produto ---------------------------------------------------------------------------------
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null,
    'd7310000-0000-4000-8000-0000000000b1') #>> '{sales,month_cents}',
  '5000',
  'produto A = contrato com product_id (1000) + contrato cujo produto vem da oferta (4000)'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null,
    'd7310000-0000-4000-8000-0000000000b2') #>> '{sales,month_count}',
  '1',
  'produto B tem uma venda'
);

-- Canal e dono ----------------------------------------------------------------------------
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, 'ANUNCIO_META') #>> '{sales,month_cents}',
  '1000',
  'canal Anúncio Meta'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, 'NAO_INFORMADO') #>> '{sales,month_cents}',
  '4000',
  'venda sem lead de origem conta como NAO_INFORMADO'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, null, 'VENDEDOR') #>> '{sales,month_cents}',
  '2000',
  'dono Vendedor'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, null, 'EVA_INTERNO') #>> '{sales,month_count}',
  '2',
  'dono Eva (interno) inclui quem não tem lead de origem'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null,
    'd7310000-0000-4000-8000-0000000000b1', 'WHATSAPP') #>> '{sales,month_count}',
  '0',
  'filtros se combinam: produto A com canal WhatsApp não tem venda'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, 'ANUNCIO_META') #>> '{recurring,month_cents}',
  '1000',
  'o faturado do mês também respeita o canal'
);

-- Período ---------------------------------------------------------------------------------
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1',
    (now() at time zone 'America/Sao_Paulo')::date - 1, (now() at time zone 'America/Sao_Paulo')::date) #>> '{funnel,days}',
  '2',
  'período de ontem a hoje tem 2 dias'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1',
    (now() at time zone 'America/Sao_Paulo')::date - 1, (now() at time zone 'America/Sao_Paulo')::date) #>> '{sales,period_cents}',
  '7000',
  'o total do período soma as vendas da janela'
);
select is(
  public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1',
    (now() at time zone 'America/Sao_Paulo')::date - 30, (now() at time zone 'America/Sao_Paulo')::date - 10) #>> '{sales,period_cents}',
  '0',
  'uma janela antiga não pega a venda de hoje'
);
select throws_ok(
  $$select public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', current_date, current_date - 1)$$,
  '22023', 'eva_cockpit_period_invalid',
  'período invertido é recusado'
);
select throws_ok(
  $$select public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', current_date - 400, current_date)$$,
  '22023', 'eva_cockpit_period_invalid',
  'período acima de 366 dias é recusado'
);
select is(
  (public.eva_cockpit_snapshot('d7310000-0000-4000-8000-0000000000e1', null, null, null, 'WHATSAPP') #>> '{filters,channel}'),
  'WHATSAPP',
  'a resposta devolve os filtros aplicados'
);

-- Sob a RLS de quem chama ---------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000c0"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_cockpit_snapshot(gen_random_uuid(), null, null, gen_random_uuid(), 'SITE', 'REVENDA')$$,
  'um usuário comum roda o Cockpit filtrado sob a própria RLS (sem ver a empresa dos outros)'
);
reset role;

select * from finish();
rollback;
