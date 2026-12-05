-- Synthetic full-schema pgTAP test. No provider, charge, contract, or benefit effect.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.eva_reason_codes(code,domain,title,risk_class) values
 ('CLEVEL_DECISION','GOVERNANCE','Synthetic C-Level decision','HIGH'),
 ('FINANCE_CONTROL','FINANCE','Synthetic financial control','HIGH')
on conflict(code) do nothing;

insert into auth.users(id,email) values
 ('12000000-0000-4000-8000-000000000001','mobimedical-owner@example.invalid'),
 ('12000000-0000-4000-8000-000000000002','mobimedical-denied@example.invalid')
on conflict(id) do nothing;
insert into public.profiles(id,active) values
 ('12000000-0000-4000-8000-000000000001',true),
 ('12000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role)
values ('12000000-0000-4000-8000-000000000001','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'12000000-0000-4000-8000-000000000001','Synthetic MobiMedical offer owner')
on conflict(singleton) do update set user_id=excluded.user_id,appointment_reason=excluded.appointment_reason;

insert into public.crm_empresas(id,name,slug) values
 ('22000000-0000-4000-8000-000000000001','MobiMedical fixture','mobimedical-offer-fixture'),
 ('22000000-0000-4000-8000-000000000002','Other fixture','mobimedical-offer-other')
on conflict(id) do nothing;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
values('22000000-0000-4000-8000-000000000001','12345678000190','Synthetic MobiMedical legal entity',now(),'12000000-0000-4000-8000-000000000001')
on conflict(empresa_id) do update set verified_at=excluded.verified_at,verified_by=excluded.verified_by;
-- Fresh migration replay seeds the registry with a generated UUID. Isolate that
-- seed inside this rolled-back fixture before reproducing the verified release
-- product identity; never rename or replace any production registry row.
update public.eva_products set code='MOBIMEDICAL_PGTAP_BASELINE'
where code='MOBIMEDICAL' and id<>'60b8234a-cc43-4976-81ed-2919b3fde541';
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
values('60b8234a-cc43-4976-81ed-2919b3fde541','MOBIMEDICAL','Synthetic MobiMedical plan','active',true,false)
on conflict(id) do update set status='active',sales_enabled=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('22000000-0000-4000-8000-000000000001', '12000000-0000-4000-8000-000000000001', 'operator'),
  ('22000000-0000-4000-8000-000000000002', '12000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values('52000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','MobiMedical fixture','prospecting','active'),
 ('52000000-0000-4000-8000-000000000002','12000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000002','Other tenant agent','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number)
values('62000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','5511999999999'),
 ('62000000-0000-4000-8000-000000000002','52000000-0000-4000-8000-000000000002','22000000-0000-4000-8000-000000000002','5511888888888');
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active,legacy_source,legacy_id)
values('42000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','MobiMedical Mensal','monthly',3990,true,'gestor_clinica_catalog','mobimedical-p3990');

create function pg_temp.activate(p_key text,p_reason text default 'Synthetic approved MobiMedical activation',p_actor uuid default '12000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_finance_mobimedical_offer_activate('22000000-0000-4000-8000-000000000001',p_actor,'42000000-0000-4000-8000-000000000001','fixture-v1',p_key,p_reason); $$;
create function pg_temp.pause(p_key text,p_reason text default 'Synthetic pause') returns jsonb language sql as $$
 select public.eva_finance_mobimedical_offer_pause('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001',p_key,p_reason); $$;
create function pg_temp.upsert_new(p_key text) returns jsonb language sql as $$
 select public.eva_finance_mobimedical_offer_upsert('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001',null,'MobiMedical Anual',4990,'annual',p_key,'Synthetic new paused plan'); $$;
create function pg_temp.upsert_existing(p_offer uuid,p_key text) returns jsonb language sql as $$
 select public.eva_finance_mobimedical_offer_upsert('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001',p_offer,'MobiMedical Editado',4290,'monthly',p_key,'Synthetic binding reset'); $$;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table side_effect_before as select
 (select count(*) from public.eva_finance_payments) payments,
 (select count(*) from public.eva_finance_contracts) contracts,
 (select count(*) from public.eva_clinic_entitlements) entitlements;
select extensions.is((select count(*)::integer from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001' and active=true and amount_cents=3990),1,'existing P.A3990 starts active but pending binding');
select extensions.is((select jsonb_typeof(public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001'))),'object','snapshot is a governed object');
select extensions.ok((select public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001') ? 'plans'),'snapshot exposes plans');
select extensions.ok((select public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001') ? 'permissions'),'snapshot exposes permissions');
select extensions.ok((select (public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001')->'permissions') ? 'canManage'),'snapshot exposes canManage');
select extensions.ok((select (public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001')->'permissions') ? 'canActivate'),'snapshot exposes canActivate');
select extensions.is((select jsonb_array_length(public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001')->'plans')),1,'owner snapshot returns the existing offer');

select extensions.lives_ok($$select pg_temp.activate('act1')$$,'owner activation succeeds atomically');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),true,'valid activation changes offer to active');
select extensions.is((select sale_approval->>'validUntil' from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),'infinity','activation binds an infinite validity window');
select extensions.is((select count(*)::integer from public.eva_commands where command_type='finance.mobimedical.offer.activate' and idempotency_key='act1'),1,'activation command is recorded once');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='finance.mobimedical.offer.activated' and aggregate_id='42000000-0000-4000-8000-000000000001'),1,'activation event is recorded once');
select extensions.is((select count(*) from public.eva_finance_payments),(select payments from side_effect_before),'activation creates no payment');
select extensions.is((select count(*) from public.eva_finance_contracts),(select contracts from side_effect_before),'activation creates no contract');
select extensions.is((select count(*) from public.eva_clinic_entitlements),(select entitlements from side_effect_before),'activation creates no benefit');

select extensions.is((select (pg_temp.activate('act1')->>'replayed')::boolean),true,'exact activation key replays');
select extensions.throws_ok($$select pg_temp.activate('act1','Changed reason')$$,'23505','mobimedical_offer_idempotency_conflict','changed activation payload cannot reuse key');
select extensions.lives_ok($$select pg_temp.pause('mobimedical-pause-1')$$,'owner can pause active offer');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),false,'pause changes offer to paused');
select extensions.is((select (public.eva_finance_mobimedical_offer_snapshot('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001')->'plans'->0->>'commercialState')),'PAUSADO','snapshot exposes paused state');
select extensions.is((select (pg_temp.activate('act1')->>'replayed')::boolean),true,'replay after pause does not reactivate');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),false,'activation replay after pause preserves paused state');

create temp table new_upsert_result as select pg_temp.upsert_new('mobimedical-upsert-1') result;
select extensions.is((select (result->>'active')::boolean from new_upsert_result),false,'new upsert creates a paused offer');
select extensions.is((select legacy_source from public.eva_finance_offers where id=(select (result->>'offerId')::uuid from new_upsert_result)),'eva_mobimedical_plan_control','new offer uses governed source, not fake legacy source');
select extensions.is((select legacy_id from public.eva_finance_offers where id=(select (result->>'offerId')::uuid from new_upsert_result)),(select result->>'commandId' from new_upsert_result),'new offer legacy id is the command UUID');
select extensions.throws_ok($$select public.eva_finance_mobimedical_offer_activate('22000000-0000-4000-8000-000000000002','12000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001','fixture-v1','wrong-tenant','wrong tenant')$$,'22023','mobimedical_offer_not_found','valid owner cannot activate an offer from another tenant');
select extensions.throws_ok($$select pg_temp.activate('nonowner-1','Non-owner','12000000-0000-4000-8000-000000000002')$$,'42501','mobimedical_offer_owner_required','non-owner is denied');

update public.eva_products set sales_enabled=false where id='60b8234a-cc43-4976-81ed-2919b3fde541';
select extensions.throws_ok($$select pg_temp.activate('disabled-product-1')$$,'22023','sale_product_unavailable','disabled product rejects activation');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),false,'disabled product rollback keeps offer paused');
update public.eva_products set sales_enabled=true where id='60b8234a-cc43-4976-81ed-2919b3fde541';
update public.eva_finance_tenant_legal_identities set verified_at=null,verified_by=null where empresa_id='22000000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select pg_temp.activate('invalid-legal-1')$$,'22023','sale_legal_identity_unverified','unverified legal identity rejects activation');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),false,'legal identity rollback keeps offer paused');
update public.eva_finance_tenant_legal_identities set verified_at=now(),verified_by='12000000-0000-4000-8000-000000000001' where empresa_id='22000000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select pg_temp.activate('mobimedical-activate-2','Second valid binding')$$,'23505','sale_binding_version_reused','reactivation cannot reuse an approved version');
select extensions.lives_ok($$select public.eva_finance_mobimedical_offer_activate('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001','fixture-v2','mobimedical-activate-2','Second valid binding')$$,'valid second activation creates a current binding');
select extensions.is((select jsonb_array_length(public.eva_finance_mobimedical_prompt_context('52000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001'))),1,'active valid binding is visible in prompt context');
update public.eva_finance_offers set amount_cents=4990 where id='42000000-0000-4000-8000-000000000001';
select extensions.is((select jsonb_array_length(public.eva_finance_mobimedical_prompt_context('52000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001'))),0,'changed offer hash excludes stale binding from prompt context');
select extensions.lives_ok($$select pg_temp.upsert_existing('42000000-0000-4000-8000-000000000001','mobimedical-edit-1')$$,'editing an offer resets its binding');
select extensions.is((select active from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),false,'editing resets active state to paused');
select extensions.is((select sale_approval from public.eva_finance_offers where id='42000000-0000-4000-8000-000000000001'),null::jsonb,'editing clears the old binding');

select extensions.is((select jsonb_array_length(public.eva_finance_mobimedical_prompt_context('52000000-0000-4000-8000-000000000002','62000000-0000-4000-8000-000000000002'))),0,'wrong tenant context is empty');
select extensions.is((select jsonb_array_length(public.eva_finance_mobimedical_prompt_context('52000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000002'))),0,'wrong agent or conversation context is empty');
select extensions.throws_ok($$update public.eva_commands set payload='{}' where command_type like 'finance.mobimedical.offer.%'$$,'42501','mobimedical_offer_evidence_immutable','offer commands are immutable');
select extensions.throws_ok($$delete from public.eva_event_ledger where event_type like 'finance.mobimedical.offer.%'$$,'42501','mobimedical_offer_evidence_immutable','offer events are immutable');
select extensions.is((select count(*) from public.eva_finance_payments),(select payments from side_effect_before),'no payment side effect after all failures');
select extensions.is((select count(*) from public.eva_finance_contracts),(select contracts from side_effect_before),'no contract side effect after all failures');
select extensions.is((select count(*) from public.eva_clinic_entitlements),(select entitlements from side_effect_before),'no benefit side effect after all failures');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_mobimedical_offer_activate(uuid,uuid,uuid,text,text,text)','EXECUTE'),'browser cannot activate offers');
select * from extensions.finish();
rollback;
