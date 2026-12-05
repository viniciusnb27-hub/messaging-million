-- ROAS por campanha e canal (20261026260000). Synthetic only; no provider call.
begin;

create extension if not exists pgtap with schema extensions;
select plan(8);

insert into public.crm_empresas (id, name, slug, active) values
  ('a5e00000-0000-4000-8000-000000000010', 'ROAS tenant', 'roas-tenant', true)
on conflict (id) do update set active = true;

select has_table('public', 'eva_ads_spend_daily', 'tabela de gasto existe');
select is((select relrowsecurity from pg_class where oid = 'public.eva_ads_spend_daily'::regclass),
  true, 'RLS ligada no gasto');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.ads_spend_import'),
  false, 'flag de importação nasce desligada');

insert into public.eva_ads_spend_daily(empresa_id, spend_date, channel, campaign_key, amount_cents, source)
values ('a5e00000-0000-4000-8000-000000000010', current_date, 'ANUNCIO_META', 'camp-1', 15000, 'manual');

select throws_ok(
  $$insert into public.eva_ads_spend_daily(empresa_id, spend_date, channel, amount_cents, source)
    values ('a5e00000-0000-4000-8000-000000000010', current_date, 'ANUNCIO_META', -1, 'manual')$$,
  '23514', null, 'gasto negativo é recusado');

select is(
  (select (r->>'spend_cents')::bigint
     from jsonb_array_elements(public.eva_roas_report('a5e00000-0000-4000-8000-000000000010', current_date, current_date)->'rows') r
    where r->>'campaign_key' = 'camp-1'),
  15000::bigint, 'relatório traz o gasto lançado');
select is(
  (select r->'roas'
     from jsonb_array_elements(public.eva_roas_report('a5e00000-0000-4000-8000-000000000010', current_date, current_date)->'rows') r
    where r->>'campaign_key' = 'camp-1'),
  '0'::jsonb, 'gasto sem receita dá ROAS zero');

select throws_ok(
  $$select public.eva_roas_report('a5e00000-0000-4000-8000-000000000010', current_date, current_date - 1)$$,
  '22023', null, 'período invertido é recusado');

select is((select has_function_privilege('anon', 'public.eva_ads_spend_ingest(uuid,text,jsonb)', 'execute')),
  false, 'ingestão não é executável por anon');

select * from finish();
rollback;
