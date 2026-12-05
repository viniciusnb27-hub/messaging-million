-- Synthetic isolated full-schema test only. No provider calls, all rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into public.eva_reason_codes(code,domain,title,risk_class) values
 ('CLEVEL_DECISION','GOVERNANCE','Synthetic C-Level decision','HIGH'),
 ('FINANCE_CONTROL','FINANCE','Synthetic financial control','HIGH') on conflict(code) do nothing;

insert into auth.users(id,email) values
 ('11000000-0000-4000-8000-000000000001','sale-owner@example.invalid'),
 ('11000000-0000-4000-8000-000000000002','sale-denied@example.invalid');
insert into public.profiles(id,active) values
 ('11000000-0000-4000-8000-000000000001',true),
 ('11000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('11000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'11000000-0000-4000-8000-000000000001','Synthetic sale preparation owner');
insert into public.crm_empresas(id,name,slug) values
 ('21000000-0000-4000-8000-000000000001','Sale fixture','sale-preparation-fixture'),
 ('21000000-0000-4000-8000-000000000002','Other fixture','sale-preparation-other');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
values('21000000-0000-4000-8000-000000000001','12345678000190','Synthetic legal entity',now(),'11000000-0000-4000-8000-000000000001');
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
values('31000000-0000-4000-8000-000000000001','SALE_PREP_FIXTURE','Synthetic product','active',true,false);
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active,legacy_source,legacy_id)
values('41000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','Synthetic offer','monthly',3990,true,'test','sale-offer');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('21000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values('51000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','Sale fixture','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number)
values('61000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','5511999999999');
insert into public.pipelines(id,name,owner_id,empresa_id)
values('71000000-0000-4000-8000-000000000001','Sale fixture','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values('72000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','Qualified','21000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number)
values('73000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','Synthetic customer','5511999999999');
insert into public.messages(id,conversation_id,role,content,created_at) values
 ('81000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','assistant','Synthetic offer at BRL 39.90 monthly',now()-interval '3 minutes'),
 ('81000000-0000-4000-8000-000000000002','61000000-0000-4000-8000-000000000001','user','I explicitly accept the synthetic offer at BRL 39.90 monthly.',now()-interval '2 minutes'),
 ('81000000-0000-4000-8000-000000000003','61000000-0000-4000-8000-000000000001','user','Synthetic customer 12345678901 fixture@example.invalid 5511999999999',now()-interval '1 minute');
create temp table sale_test_input as select jsonb_build_object(
 'leadId','73000000-0000-4000-8000-000000000001','conversationId','61000000-0000-4000-8000-000000000001',
 'offerId','41000000-0000-4000-8000-000000000001','expectedApprovalVersion','fixture-v1',
 'offerMessageId','81000000-0000-4000-8000-000000000001','acceptanceMessageId','81000000-0000-4000-8000-000000000002',
 'identityMessageId','81000000-0000-4000-8000-000000000003','dueDate',current_date+1,'idempotencyKey','fixture-prepare',
 'reason','Reviewed synthetic acceptance and identity','acceptanceVerified',true,'identityVerified',true,
 'customer',jsonb_build_object('personKind','person','legalName','Synthetic customer','document','12345678901','email','fixture@example.invalid','phone','5511999999999')) input;
create function pg_temp.sale_prepare(extra jsonb default '{}'::jsonb, actor uuid default '11000000-0000-4000-8000-000000000001')
returns jsonb language sql as $$ select public.eva_finance_prepare_accepted_sale('21000000-0000-4000-8000-000000000001',actor,input||extra) from sale_test_input $$;
create function pg_temp.sale_approve() returns jsonb language sql as $$
 select public.eva_finance_approve_offer_sale_binding('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001',
 '41000000-0000-4000-8000-000000000001','31000000-0000-4000-8000-000000000001','synthetic-reviewed-source','fixture-v1',
 now()-interval '1 hour',now()+interval '1 day','fixture-approval','Synthetic reviewed product and legal binding'); $$;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.throws_ok($$select pg_temp.sale_prepare()$$,'22023','sale_offer_approval_invalid','unbound offer cannot prepare a sale');
select extensions.lives_ok($$select pg_temp.sale_approve()$$,'owner explicitly approves binding without financial effect');
select extensions.is((pg_temp.sale_approve()->>'replayed')::boolean,true,'approval replay is idempotent');
select extensions.throws_ok($$select pg_temp.sale_prepare('{}','11000000-0000-4000-8000-000000000002')$$,'42501','sale_preparation_actor_required','service transport does not confer finance authority on another actor');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"acceptanceVerified":false}')$$,'22023','sale_explicit_review_required','unreviewed acceptance denied');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"identityVerified":false}')$$,'22023','sale_explicit_review_required','unreviewed customer identity denied');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"arbitraryField":"not allowed"}')$$,'22023','sale_unknown_input_fields','unknown payload fields cannot store arbitrary content');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"conversationId":"61000000-0000-4000-8000-000000000099"}')$$,'42501','sale_conversation_scope_mismatch','conversation context is bound to the lead');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"acceptanceMessageId":"81000000-0000-4000-8000-000000000001"}')$$,'22023','sale_message_evidence_invalid','outbound text cannot stand in for inbound acceptance');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"expectedApprovalVersion":"stale"}')$$,'22023','sale_offer_approval_invalid','stale offer approval denied');
select extensions.throws_ok($$select public.eva_finance_prepare_accepted_sale('21000000-0000-4000-8000-000000000002','11000000-0000-4000-8000-000000000001',input) from sale_test_input$$,'42501','sale_conversation_scope_mismatch','a valid owner cannot move the lead to another company');
update public.eva_products set sales_enabled=false where id='31000000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select pg_temp.sale_prepare()$$,'22023','sale_product_unavailable','unsellable product denied');
update public.eva_products set sales_enabled=true where id='31000000-0000-4000-8000-000000000001';
create temp table legal_before as select * from public.eva_finance_tenant_legal_identities where empresa_id='21000000-0000-4000-8000-000000000001';
update public.eva_finance_tenant_legal_identities set legal_name='Changed legal identity' where empresa_id='21000000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select pg_temp.sale_prepare()$$,'22023','sale_legal_identity_changed','changed legal identity requires reviewed binding');
update public.eva_finance_tenant_legal_identities set legal_name=legal_before.legal_name,updated_at=legal_before.updated_at from legal_before where eva_finance_tenant_legal_identities.empresa_id=legal_before.empresa_id;
select extensions.throws_ok($$select pg_temp.sale_prepare(jsonb_build_object('customer',(input->'customer')||'{"phone":"5511888888888"}'::jsonb)) from sale_test_input$$,'22023','sale_customer_phone_mismatch','customer identity must match the current lead');

update public.eva_finance_offers set amount_cents=4990 where id='41000000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select pg_temp.sale_prepare()$$,'22023','sale_offer_approval_invalid','changed offer price requires new approval');
update public.eva_finance_offers set amount_cents=3990 where id='41000000-0000-4000-8000-000000000001';
create temp table sale_before as select
 (select count(*) from public.eva_finance_payments) payments,
 (select count(*) from public.eva_finance_receivables) receivables,
 (select count(*) from public.eva_clinic_entitlements) entitlements,
 (select to_jsonb(l) from public.crm_leads l where id='73000000-0000-4000-8000-000000000001') lead;
create temp table sale_result as select pg_temp.sale_prepare() result;
select extensions.is((select result->>'status' from sale_result),'DRAFT_PREPARED','draft prepared, never paid or activated');
select extensions.is((select result->>'checkoutUrl' from sale_result),null::text,'no fabricated checkout URL');
select extensions.is((select count(*)::integer from public.eva_finance_contracts where legacy_source='eva_accepted_sale'),1,'one canonical contract');
select extensions.is((select count(*)::integer from public.eva_finance_installments where legacy_source='eva_accepted_sale'),1,'one pending canonical installment');
select extensions.is((select status from public.eva_finance_contracts where id=(select (result->>'contractId')::uuid from sale_result)),'draft','contract remains a draft');
select extensions.ok((select commercial_snapshot ? 'preparationCommandId' and commercial_snapshot#>>'{offer,amount_cents}'='3990'
 from public.eva_finance_contracts where id=(select (result->>'contractId')::uuid from sale_result)),'approved commercial snapshot is stored on the existing contract');
select extensions.ok((select payload#>>'{input,customerFingerprint}' is not null and not(payload->'input' ? 'customer')
 and payload::text not like '%12345678901%' and payload::text not like '%fixture@example.invalid%'
 and payload::text not like '%5511999999999%' and payload::text not like '%Synthetic customer%'
 from public.eva_commands where id=(select (result->>'commandId')::uuid from sale_result)),'command stores no raw customer identity');
select extensions.ok((select approved_by=actor_user_id and approved_at is not null from public.eva_commands
 where id=(select (result->>'commandId')::uuid from sale_result)),'reviewing actor and approval timestamp are recorded');
select extensions.ok((select status='pending' and external_charge_id is null from public.eva_finance_installments where id=(select (result->>'installmentId')::uuid from sale_result)),'no provider charge is attached');
select extensions.is(pg_temp.sale_prepare()->>'contractId',(select result->>'contractId' from sale_result),'replay returns the existing contract');
select extensions.is((select count(*)::integer from public.eva_finance_contracts where legacy_source='eva_accepted_sale'),1,'replay creates no duplicate');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"reason":"changed"}')$$,'23505','sale_idempotency_conflict','changed request cannot reuse the same key');
select extensions.throws_ok($$select pg_temp.sale_prepare('{"idempotencyKey":"duplicate-acceptance"}')$$,'23505','sale_acceptance_already_consumed','another key cannot consume the same acceptance twice');
select extensions.ok((select payments=(select count(*) from public.eva_finance_payments) and receivables=(select count(*) from public.eva_finance_receivables) and entitlements=(select count(*) from public.eva_clinic_entitlements) from sale_before),'preparation creates no money or benefit');
select extensions.is((select to_jsonb(l) from public.crm_leads l where id='73000000-0000-4000-8000-000000000001'),(select lead from sale_before),'lead is not marked won or otherwise changed');
select extensions.throws_ok($$update public.eva_commands set payload='{}' where command_type='finance.accepted-sale.prepare' and empresa_id='21000000-0000-4000-8000-000000000001'$$,'42501','sale_evidence_immutable','command evidence is immutable');
select extensions.throws_ok($$delete from public.eva_event_ledger where event_type='finance.accepted-sale.prepared' and empresa_id='21000000-0000-4000-8000-000000000001'$$,'42501','sale_evidence_immutable','event snapshot cannot be deleted');
select extensions.throws_ok($$update public.eva_finance_contracts set commercial_snapshot='{}' where legacy_source='eva_accepted_sale'$$,'42501','sale_evidence_immutable','contract snapshot cannot be rewritten');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb)','EXECUTE'),'browser cannot prepare a sale directly');
select extensions.ok(not has_function_privilege('anon','public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb)','EXECUTE'),'anonymous users cannot prepare a sale');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_approve_offer_sale_binding(uuid,uuid,uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,text,text)','EXECUTE'),'browser cannot approve an offer binding directly');
select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select extensions.throws_ok($$select pg_temp.sale_prepare()$$,'42501','sale_preparation_actor_required','non-service invocation denied even with owner parameter');
select * from extensions.finish();
rollback;
