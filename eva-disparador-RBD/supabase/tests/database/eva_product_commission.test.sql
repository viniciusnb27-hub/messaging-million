begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id, email) values
  ('97500000-0000-4000-8000-0000000000a1', 'commission-owner@example.invalid'),
  ('97500000-0000-4000-8000-0000000000a2', 'commission-finance@example.invalid'),
  ('97500000-0000-4000-8000-0000000000a3', 'commission-stranger@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97500000-0000-4000-8000-0000000000a1', true), ('97500000-0000-4000-8000-0000000000a2', true),
  ('97500000-0000-4000-8000-0000000000a3', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97500000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97500000-0000-4000-8000-0000000000a1', 'Synthetic commission test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97500000-0000-4000-8000-0000000000e0', 'Commission Empresa', 'commission-empresa', true),
  ('97500000-0000-4000-8000-0000000000e1', 'Commission Outra', 'commission-outra', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active, permissions) values
  ('97500000-0000-4000-8000-0000000000e0', '97500000-0000-4000-8000-0000000000a2', 'operator', true, '{"eva_finance_read":true}'),
  ('97500000-0000-4000-8000-0000000000e1', '97500000-0000-4000-8000-0000000000a3', 'operator', true, '{"eva_finance_read":true}');

-- Semente da MobiMedical = números de hoje.
select is((select reseller_share_bps from private.eva_product_commission_policies p join public.eva_products e on e.id = p.product_id
  where e.code = 'MOBIMEDICAL' and p.version = '20261004'), 3000, 'MobiMedical: revenda 30%');
select is((select seller_threshold_cents from private.eva_product_commission_policies p join public.eva_products e on e.id = p.product_id
  where e.code = 'MOBIMEDICAL' and p.version = '20261004'), 500000::bigint, 'MobiMedical: meta R$ 5.000');
select is((select seller_rate_bps from private.eva_product_commission_policies p join public.eva_products e on e.id = p.product_id
  where e.code = 'MOBIMEDICAL' and p.version = '20261004'), 5000, 'MobiMedical: 50% acima da meta');
select is((select seller_installments from private.eva_product_commission_policies p join public.eva_products e on e.id = p.product_id
  where e.code = 'MOBIMEDICAL' and p.version = '20261004'), 3, 'MobiMedical: 3 parcelas');

select ok(not has_table_privilege('authenticated', 'private.eva_product_commission_policies', 'SELECT'), 'authenticated não lê a tabela');
select ok(not has_function_privilege('anon', 'public.eva_product_commission_policy(text,date)', 'EXECUTE'), 'anon não lê política');
select throws_ok($$update private.eva_product_commission_policies set seller_rate_bps = 9000$$,
  '55000', 'eva_product_commission_policy_immutable', 'versão publicada não muda');

-- Leitura: política em vigor; produto sem política devolve nulo.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97500000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select is(public.eva_product_commission_policy('MOBIMEDICAL', date '2026-10-22')#>>'{policy,version}', '20261004', 'política em vigor');
select is(public.eva_product_commission_policy('MOBIMEDICAL', date '2026-10-01')->'policy', 'null'::jsonb, 'antes da vigência não há política');
select is(public.eva_product_commission_policy('MOBIPEDIDOS')->'policy', 'null'::jsonb, 'produto sem regra ainda');
select throws_ok($$select public.eva_product_commission_policy_publish('MOBIPEDIDOS', '{"version":"v1","effectiveFrom":"2026-11-01"}'::jsonb, 'Sem ser dono')$$,
  '42501', 'eva_billing_account_owner_required', 'só o dono publica');
select is(public.eva_product_commission_sources('97500000-0000-4000-8000-0000000000e0', 'MOBIMEDICAL', date '2026-10-01')->'contracts',
  '[]'::jsonb, 'financeiro da empresa lê as fontes');
select throws_ok($$select public.eva_product_commission_sources('97500000-0000-4000-8000-0000000000e1', 'MOBIMEDICAL', date '2026-10-01')$$,
  '42501', 'eva_product_commission_access_denied', 'não lê fontes de outra empresa');
select throws_ok($$select public.eva_product_commission_sources('97500000-0000-4000-8000-0000000000e0', 'MOBIMEDICAL', date '2026-10-15')$$,
  '22023', 'eva_product_commission_period_invalid', 'mês inválido');

-- Dono publica nova versão; a anterior da mesma data é aposentada.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97500000-0000-4000-8000-0000000000a1"}', true);
select is(public.eva_product_commission_policy_publish('MOBIPEDIDOS', jsonb_build_object('version', 'mp-v1', 'effectiveFrom', '2026-11-01',
  'resellerShareBps', 2000, 'sellerThresholdCents', 0, 'sellerRateBps', 1000, 'sellerInstallments', 1, 'funding', 'operator'),
  'Regra de teste')->>'version', 'mp-v1', 'dono publica regra do MobiPedidos');
select is(public.eva_product_commission_policy_publish('MOBIPEDIDOS', jsonb_build_object('version', 'mp-v2', 'effectiveFrom', '2026-11-01',
  'resellerShareBps', 2500, 'sellerThresholdCents', 0, 'sellerRateBps', 1000, 'sellerInstallments', 1, 'funding', 'operator'),
  'Correção de teste')->>'resellerShareBps', '2500', 'nova versão substitui');
select is(public.eva_product_commission_policy('MOBIPEDIDOS', date '2026-11-02')#>>'{policy,version}', 'mp-v2', 'vale a versão nova');
reset role;
select is((select status from private.eva_product_commission_policies where version = 'mp-v1'), 'retired', 'versão anterior aposentada, não apagada');
select is((select count(*)::int from private.eva_product_commission_policies p join public.eva_products e on e.id = p.product_id
  where e.code = 'MOBIMEDICAL' and p.status = 'active'), 1, 'MobiMedical não muda');

select * from finish();
rollback;
