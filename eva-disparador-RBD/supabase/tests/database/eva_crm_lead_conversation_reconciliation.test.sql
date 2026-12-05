-- Synthetic full-schema regression test. No message, provider, finance, or clinic effect.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('12000000-0000-4000-8000-000000000001', 'reconciliation-owner@example.invalid'),
  ('12000000-0000-4000-8000-000000000002', 'reconciliation-denied@example.invalid');
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id, name, active) values
  ('12000000-0000-4000-8000-000000000001', 'Reconciliation owner', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('12000000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '12000000-0000-4000-8000-000000000001', 'Synthetic reconciliation owner');
insert into public.crm_empresas(id, name, slug)
values ('22000000-0000-4000-8000-000000000001', 'Reconciliation fixture', 'reconciliation-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('22000000-0000-4000-8000-000000000001', '12000000-0000-4000-8000-000000000001', 'admin', true),
  ('22000000-0000-4000-8000-000000000001', '12000000-0000-4000-8000-000000000002', 'admin', true);
insert into public.pipelines(id, name, owner_id, empresa_id)
values ('72000000-0000-4000-8000-000000000001', 'Reconciliation fixture', '12000000-0000-4000-8000-000000000001', '22000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
values ('73000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', 'Qualified', '22000000-0000-4000-8000-000000000001');
insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('52000000-0000-4000-8000-000000000001', '12000000-0000-4000-8000-000000000001', '22000000-0000-4000-8000-000000000001', 'Reconciliation fixture', 'prospecting', 'active');
insert into public.conversations(id, agent_id, empresa_id, contact_number, status)
values
  ('62000000-0000-4000-8000-000000000001', '52000000-0000-4000-8000-000000000001', '22000000-0000-4000-8000-000000000001', '5511999999999', 'closed'),
  ('62000000-0000-4000-8000-000000000002', '52000000-0000-4000-8000-000000000001', '22000000-0000-4000-8000-000000000001', '55 (11) 99999-9999', 'active');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number)
values ('82000000-0000-4000-8000-000000000001', '22000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '73000000-0000-4000-8000-000000000001', '62000000-0000-4000-8000-000000000001', 'Synthetic customer', '5511999999999');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value)
values ('22000000-0000-4000-8000-000000000001', '82000000-0000-4000-8000-000000000001', 'phone', '5511999999999', '5511999999999')
on conflict (empresa_id, kind, canonical_value) do nothing;

select set_config('request.jwt.claims', '{"sub":"12000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select extensions.ok(
  (public.eva_crm_lead_conversation_reconciliation_context('82000000-0000-4000-8000-000000000001')->>'eligible')::boolean
  and (public.eva_crm_lead_conversation_reconciliation_context('82000000-0000-4000-8000-000000000001')->>'candidateCount')::integer = 1,
  'only the same-company active canonical-phone conversation is eligible'
);
create temp table reconciliation_result as
select public.eva_crm_relink_lead_conversation(
  '82000000-0000-4000-8000-000000000001',
  '62000000-0000-4000-8000-000000000001',
  '62000000-0000-4000-8000-000000000002',
  'Synthetic closed-to-active reconciliation',
  'synthetic-reconciliation-v1'
) result;
select extensions.is(
  (select result->>'status' from reconciliation_result),
  'EXECUTED',
  'governed reconciliation executes without an external effect'
);
select extensions.is(
  (select conversation_id from public.crm_leads where id = '82000000-0000-4000-8000-000000000001'),
  '62000000-0000-4000-8000-000000000002'::uuid,
  'lead points to the active conversation after reconciliation'
);
select extensions.is(
  (select count(*)::integer from public.eva_commands where command_type = 'crm.lead.conversation.reconcile'),
  1,
  'one idempotent command is recorded'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_audit_events where action = 'lead_conversation_reconciled'),
  1,
  'one lead audit receipt is recorded'
);
select extensions.is(
  (select count(*)::integer from public.eva_event_ledger where event_type = 'crm.lead.conversation.reconciled'),
  1,
  'one immutable event is recorded'
);
select extensions.is(
  public.eva_crm_relink_lead_conversation(
    '82000000-0000-4000-8000-000000000001',
    '62000000-0000-4000-8000-000000000001',
    '62000000-0000-4000-8000-000000000002',
    'Synthetic closed-to-active reconciliation',
    'synthetic-reconciliation-v1'
  )->>'replayed',
  'true',
  'the exact retry replays the governed receipt'
);
select extensions.throws_ok(
  $$select public.eva_crm_relink_lead_conversation('82000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000002','Changed request','synthetic-reconciliation-v1')$$,
  '22023',
  'Conversation reconciliation idempotency conflict',
  'a changed request cannot reuse the reconciliation idempotency key'
);
select set_config('request.jwt.claims', '{"sub":"12000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
select extensions.throws_ok(
  $$select public.eva_crm_lead_conversation_reconciliation_context('82000000-0000-4000-8000-000000000001')$$,
  '42501',
  'C-Level customer scope required for conversation reconciliation',
  'a non-C-Level company member cannot discover candidates'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_crm_relink_lead_conversation(uuid,uuid,uuid,text,text)', 'EXECUTE'),
  'anonymous callers cannot reconcile a lead conversation'
);
select * from extensions.finish();
rollback;
