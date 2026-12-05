begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

select has_table('public','eva_applications','historical application registry is preserved under explicit name');
select has_view('public','eva_application_catalog','application catalog compatibility view exists');
select has_table('public','eva_products','business product registry exists');
select col_type_is('public','eva_applications','id','text','application registry keeps historical text id');
select col_type_is('public','eva_products','id','uuid','business product registry uses uuid id');
select has_column('public','eva_products','code','business product registry has business code');
select has_table('public','eva_product_access','historical application access remains present');
select has_view('public','eva_my_products','historical my-products application view remains present');

select has_column('public','eva_action_items','created_by','Action Center stores original actor');
select has_column('public','eva_action_items','updated_by','Action Center stores latest actor');
select has_function('public','eva_action_item_upsert',array['uuid','text','text','text','timestamp with time zone','uuid','text','text','uuid','jsonb','uuid'],'governed Action Center writer exists');

select has_function('public','eva_intercompany_pair_upsert',array['uuid','uuid','date','text','bigint','text'],'bilateral intercompany command exists');
select has_function('public','eva_intercompany_pair_reconcile',array['uuid','uuid','text'],'bilateral intercompany reconciliation exists');

select is((select status from public.eva_products where code='MOBIMEDICAL'),'active','MobiMedical business product is active');
select is((select status from public.eva_products where code='FREEMOBI'),'planned','Freemobi business product is prepared but not launched');
select is(
  (select count(*)::bigint from public.eva_application_catalog),
  (select count(*)::bigint from public.eva_applications),
  'application compatibility catalog reflects the historical registry on clean replay'
);
select ok(
  case
    when to_regprocedure('public.eva_enforce_portal_data_api()') is null then true
    else not has_function_privilege('anon', to_regprocedure('public.eva_enforce_portal_data_api()'), 'EXECUTE')
  end,
  'anon cannot execute portal Data API SECURITY DEFINER function when present'
);

select * from finish();
rollback;
