-- Dono, canal, repasse, comissão e centro de custo do lead (20261026220000).
-- Synthetic only; everything rolls back.
begin;

create extension if not exists pgtap with schema extensions;
select plan(30);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('1ead0000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lead-attr-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('1ead0000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lead-attr-seller@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('1ead0000-0000-4000-8000-000000000001', 'Attr Admin', 'lead-attr-admin@example.test', true),
  ('1ead0000-0000-4000-8000-000000000002', 'Attr Seller', 'lead-attr-seller@example.test', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('1ead0000-0000-4000-8000-000000000010', 'Lead attribution tenant', 'lead-attr-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('1ead0000-0000-4000-8000-000000000010', '1ead0000-0000-4000-8000-000000000001', 'admin', '{}'::jsonb, true),
  ('1ead0000-0000-4000-8000-000000000010', '1ead0000-0000-4000-8000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('1ead0000-0000-4000-8000-000000000002', 'seller')
on conflict do nothing;
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  franchise_owner_user_id, active
) values (
  '1ead0000-0000-4000-8000-000000000201', '1ead0000-0000-4000-8000-000000000010', 'REVENDA-X',
  'Revenda X', 'franchise_external', 'management_only', 0, 3000, '1ead0000-0000-4000-8000-000000000002', true
) on conflict (id) do update set active = true;
insert into public.pipelines(id,name,owner_id,position,empresa_id)
values('1ead0000-0000-4000-8000-000000000301','Attr pipeline','1ead0000-0000-4000-8000-000000000001',0,'1ead0000-0000-4000-8000-000000000010');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id)
values('1ead0000-0000-4000-8000-000000000302','1ead0000-0000-4000-8000-000000000301','New',0,'slate','1ead0000-0000-4000-8000-000000000010');
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id)
values('1ead0000-0000-4000-8000-000000000301','1ead0000-0000-4000-8000-000000000002',0,'1ead0000-0000-4000-8000-000000000010');

select has_table('public', 'eva_lead_attribution', 'attribution table exists');
select has_table('public', 'eva_lead_owner_transfers', 'transfer log exists');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_lead_attribution'::regclass), 'attribution has RLS');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_lead_owner_transfers'::regclass), 'transfers have RLS');
select ok(not has_table_privilege('authenticated', 'public.eva_lead_attribution', 'insert')
  and not has_table_privilege('authenticated', 'public.eva_lead_attribution', 'update'), 'authenticated cannot write attribution');
select ok(not has_table_privilege('anon', 'public.eva_lead_attribution', 'select'), 'anon cannot read attribution');
select ok(not has_function_privilege('authenticated', 'private.eva_lead_attribution_refresh(uuid,uuid,text)', 'execute')
  and not has_function_privilege('service_role', 'private.eva_lead_attribution_refresh(uuid,uuid,text)', 'execute'),
  'refresh is trigger-only');

-- Lead A: Meta ad with campaign, no owner yet.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status)
values('1ead0000-0000-4000-8000-000000000401','1ead0000-0000-4000-8000-000000000010','1ead0000-0000-4000-8000-000000000301',
  '1ead0000-0000-4000-8000-000000000302','Lead A','active');
insert into public.crm_lead_origins(empresa_id,lead_id,source,external_id,attribution)
values('1ead0000-0000-4000-8000-000000000010','1ead0000-0000-4000-8000-000000000401','meta_lead_form','attr-a',
  '{"channel":"ANUNCIO_META","utm_source":"facebook","utm_medium":"cpc","utm_campaign":"outubro"}');
select results_eq(
  $$select channel, utm_campaign, owner, generates_commission, commission_rule, cost_center_code
    from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401'$$,
  $$values ('ANUNCIO_META'::text, 'outubro'::text, 'EVA_INTERNO'::text, false, 'SEM_COMISSAO'::text, 'ANUNCIO_META/outubro'::text)$$,
  'Meta ad lead: channel, UTM, Eva owner, no commission, cost center by channel/campaign');

-- Lead B: site origin without explicit channel, then a seller.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status)
values('1ead0000-0000-4000-8000-000000000402','1ead0000-0000-4000-8000-000000000010','1ead0000-0000-4000-8000-000000000301',
  '1ead0000-0000-4000-8000-000000000302','Lead B','active');
insert into public.crm_lead_origins(empresa_id,lead_id,source,external_id,attribution)
values('1ead0000-0000-4000-8000-000000000010','1ead0000-0000-4000-8000-000000000402','site_mobimedical','attr-b','{}');
select is((select channel from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000402'),
  'SITE', 'channel deduced from the origin source');
select set_config('request.jwt.claims', '{"sub":"1ead0000-0000-4000-8000-000000000001","role":"authenticated"}', true);
update public.crm_leads set assigned_seller_id = '1ead0000-0000-4000-8000-000000000002'
  where id = '1ead0000-0000-4000-8000-000000000402';
select results_eq(
  $$select owner_kind, owner_label, generates_commission, commission_beneficiary, commission_rule
    from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000402'$$,
  $$values ('VENDEDOR'::text, 'Attr Seller'::text, true, 'VENDEDOR:1ead0000-0000-4000-8000-000000000002'::text, 'VENDEDOR_PLANO'::text)$$,
  'seller owner pays the seller plan');
select is((select count(*)::int from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000402'),
  1, 'seller assignment is logged as a transfer');
select is((select transferred_by from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000402'),
  '1ead0000-0000-4000-8000-000000000001'::uuid, 'transfer records who changed it');

-- Lead A handed to Revenda X: who, when, why; commission per the reseller rule.
insert into private.eva_lead_commercial_assignments(empresa_id,lead_id,seller_user_id,franchise_business_unit_id,rule_snapshot,assigned_by,reason)
values('1ead0000-0000-4000-8000-000000000010','1ead0000-0000-4000-8000-000000000401','1ead0000-0000-4000-8000-000000000002',
  '1ead0000-0000-4000-8000-000000000201','{}','1ead0000-0000-4000-8000-000000000001','regiao da revenda');
select results_eq(
  $$select owner, owner_label, commission_rule, channel from public.eva_lead_attribution
    where lead_id = '1ead0000-0000-4000-8000-000000000401'$$,
  $$values ('REVENDA:1ead0000-0000-4000-8000-000000000201'::text, 'Revenda X'::text, 'REVENDA_30_LIQUIDO'::text, 'ANUNCIO_META'::text)$$,
  'reseller owner keeps the original channel and pays the reseller rule');
select results_eq(
  $$select from_owner, to_owner, reason from public.eva_lead_owner_transfers
    where lead_id = '1ead0000-0000-4000-8000-000000000401'$$,
  $$values ('EVA_INTERNO'::text, 'REVENDA:1ead0000-0000-4000-8000-000000000201'::text, 'regiao da revenda'::text)$$,
  'handoff to the reseller is logged with its reason');
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_type = 'client' and aggregate_id = '1ead0000-0000-4000-8000-000000000401'
    and event_type = 'lead.owner_changed'),
  1, 'handoff emits lead.owner_changed');
update private.eva_lead_commercial_assignments set active = false where lead_id = '1ead0000-0000-4000-8000-000000000401';
select is((select owner from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401'),
  'EVA_INTERNO', 'ending the assignment returns the lead to Eva');

-- Owner transfer RPC (Diretoria): admin only, reason required, one transfer per handoff.
select ok(has_function_privilege('authenticated', 'public.eva_lead_owner_transfer(uuid,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_lead_owner_transfer(uuid,text,text)', 'execute'),
  'only authenticated can call the transfer RPC');
select set_config('request.jwt.claims', '{"sub":"1ead0000-0000-4000-8000-000000000002","role":"authenticated"}', true);
select throws_ok(
  $$select public.eva_lead_owner_transfer('1ead0000-0000-4000-8000-000000000401', 'EVA_INTERNO', 'vendedor tenta')$$,
  '42501', null, 'a seller cannot transfer owners');
select set_config('request.jwt.claims', '{"sub":"1ead0000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select throws_ok(
  $$select public.eva_lead_owner_transfer('1ead0000-0000-4000-8000-000000000402', 'FRANQUIA:1ead0000-0000-4000-8000-000000000201', 'tipo errado')$$,
  '22023', null, 'a reseller unit is not a franchise');
select throws_ok(
  $$select public.eva_lead_owner_transfer('1ead0000-0000-4000-8000-000000000402', 'REVENDA:1ead0000-0000-4000-8000-000000000201', ' ')$$,
  '22023', null, 'the reason is required');
select is(
  (public.eva_lead_owner_transfer('1ead0000-0000-4000-8000-000000000402', 'REVENDA:1ead0000-0000-4000-8000-000000000201', 'cliente da regiao da revenda'))->>'toOwner',
  'REVENDA:1ead0000-0000-4000-8000-000000000201', 'admin hands the lead to the reseller');
select results_eq(
  $$select (select assigned_seller_id from public.crm_leads where id = '1ead0000-0000-4000-8000-000000000402'),
           (select count(*)::int from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000402')$$,
  $$values ('1ead0000-0000-4000-8000-000000000002'::uuid, 2)$$,
  'assigned seller follows the unit manager and the handoff is one transfer');
select is((select reason from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000402'
  and to_owner like 'REVENDA:%'), 'cliente da regiao da revenda', 'the handoff keeps the reason');

-- Cost center created in finance afterwards is linked by code.
insert into private.eva_finance_centers(id,empresa_id,center_kind,code,name)
values('1ead0000-0000-4000-8000-000000000501','1ead0000-0000-4000-8000-000000000010','cost','ANUNCIO_META/outubro','Meta outubro');
select results_eq(
  $$select cost_center_id, cost_center_name from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401'$$,
  $$values ('1ead0000-0000-4000-8000-000000000501'::uuid, 'Meta outubro'::text)$$,
  'finance cost center is linked by code');
update private.eva_finance_centers set active = false where id = '1ead0000-0000-4000-8000-000000000501';
select is((select cost_center_id from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401'),
  null::uuid, 'inactive cost center is unlinked, code stays');

-- Isolation: the seller sees only the lead they own.
select set_config('request.jwt.claims', '{"sub":"1ead0000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::int from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000402'),
  1, 'seller reads the attribution of their own lead');
select is((select count(*)::int from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401'),
  0, 'seller cannot read the attribution of a lead they cannot see');
select is((select count(*)::int from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000401'),
  0, 'seller cannot read transfers of a lead they cannot see');
select throws_ok(
  $$update public.eva_lead_attribution set owner_label = 'x' where lead_id = '1ead0000-0000-4000-8000-000000000402'$$,
  '42501', null, 'seller cannot edit attribution');
reset role;

-- Deleting the lead removes its derived rows (no FK on purpose).
delete from public.crm_leads where id = '1ead0000-0000-4000-8000-000000000401';
select is((select count(*)::int from public.eva_lead_attribution where lead_id = '1ead0000-0000-4000-8000-000000000401')
  + (select count(*)::int from public.eva_lead_owner_transfers where lead_id = '1ead0000-0000-4000-8000-000000000401'),
  0, 'deleting the lead removes attribution and transfers');

select * from finish();
rollback;
