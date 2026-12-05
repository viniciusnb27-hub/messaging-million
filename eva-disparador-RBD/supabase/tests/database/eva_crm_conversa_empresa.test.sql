-- 20261019230000_eva_crm_conversa_empresa: synthetic, rolled back, no message or provider effect.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Seller A (owns the device), seller B (member of B only) and the single C-Level owner.
insert into auth.users(id, email) values
  ('14000000-0000-4000-8000-00000000000a', 'conversa-seller-a@example.invalid'),
  ('14000000-0000-4000-8000-00000000000b', 'conversa-seller-b@example.invalid'),
  ('14000000-0000-4000-8000-0000000000c1', 'conversa-owner@example.invalid');
-- Company access (crm_has_empresa_access) requires an active profile.
insert into public.profiles(id, name, active) values
  ('14000000-0000-4000-8000-00000000000a', 'Vendedor A', true),
  ('14000000-0000-4000-8000-00000000000b', 'Vendedor B', true),
  ('14000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('14000000-0000-4000-8000-00000000000a', 'seller'::public.app_role),
  ('14000000-0000-4000-8000-00000000000b', 'seller'::public.app_role),
  ('14000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role);
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '14000000-0000-4000-8000-0000000000c1', 'Synthetic CRM conversa owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('24000000-0000-4000-8000-00000000000a', 'Conversa A', 'conversa-a', true),
  ('24000000-0000-4000-8000-00000000000b', 'Conversa B', 'conversa-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('24000000-0000-4000-8000-00000000000a', '14000000-0000-4000-8000-00000000000a', 'seller', true),
  ('24000000-0000-4000-8000-00000000000b', '14000000-0000-4000-8000-00000000000b', 'seller', true);

set local session_replication_role = replica;
insert into public.devices(id, user_id, name, instance_name, status) values
  ('94000000-0000-4000-8000-000000000001', '14000000-0000-4000-8000-00000000000a', 'Chip compartilhado', 'conversa-chip', 'connected');
-- Device access (user_can_access_device) requires an active device assignment to an
-- accessible company; the chip now serves company A only.
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by) values
  ('94000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-00000000000a', '14000000-0000-4000-8000-0000000000c1');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('54000000-0000-4000-8000-00000000000a', '14000000-0000-4000-8000-00000000000a', '24000000-0000-4000-8000-00000000000a', 'Agente A', 'prospecting', 'active'),
  ('54000000-0000-4000-8000-00000000000b', '14000000-0000-4000-8000-00000000000b', '24000000-0000-4000-8000-00000000000b', 'Agente B', 'prospecting', 'active');
-- The device served B before: B's conversation is still on it, already under human control.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, agent_paused, paused_by) values
  ('64000000-0000-4000-8000-0000000000a1', '54000000-0000-4000-8000-00000000000a', '94000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-00000000000a', '5541911110001', 'transferred', false, 'none'),
  ('64000000-0000-4000-8000-0000000000a2', '54000000-0000-4000-8000-00000000000a', '94000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-00000000000a', '5541911110002', 'closed', false, 'none'),
  ('64000000-0000-4000-8000-0000000000b1', '54000000-0000-4000-8000-00000000000b', '94000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-00000000000b', '5541911110003', 'active', true, 'human');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('74000000-0000-4000-8000-00000000000a', 'Funil A', '14000000-0000-4000-8000-00000000000a', 0, '24000000-0000-4000-8000-00000000000a');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('75000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', 'Novo', 0, '#64748b', '24000000-0000-4000-8000-00000000000a');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
  ('84000000-0000-4000-8000-0000000000d1', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Lead proposta', '14000000-0000-4000-8000-00000000000a', 'active'),
  ('84000000-0000-4000-8000-0000000000d2', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Lead proposta dono', '14000000-0000-4000-8000-00000000000a', 'active');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
  ('24000000-0000-4000-8000-00000000000a', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'test', date '2026-10-15'),
  ('24000000-0000-4000-8000-00000000000a', 'PERSON', 'FAMILY', 3, 3, 8990, 'test', date '2026-10-15');

-- ── 1. Conversation control stays inside the company ─────────────────────────────────────
select set_config('request.jwt.claim.sub', '14000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"14000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);

select extensions.throws_ok(
  $$select public.eva_conversation_takeover('64000000-0000-4000-8000-0000000000b1', 'CONVERSATION_TAKEOVER', null, 'iso-takeover-b')$$,
  '42501', 'Conversation is not authorized for this actor',
  'device access alone does not let seller A take over a conversation of company B'
);
select extensions.is(
  public.eva_conversation_human_send_allowed('64000000-0000-4000-8000-0000000000b1'),
  false,
  'seller A cannot send WhatsApp on a paused conversation of company B'
);
select extensions.throws_ok(
  $$select public.eva_conversation_return_to_ai('64000000-0000-4000-8000-0000000000b1', 'resumo', 'OUTCOME', 'proxima', null, 'iso-return-b')$$,
  '42501', 'Conversation is not authorized for this actor',
  'seller A cannot return a conversation of company B to the AI'
);

-- ── 2. Return to EVA really gives the conversation back to the AI ────────────────────────
select extensions.lives_ok(
  $$select public.eva_conversation_takeover('64000000-0000-4000-8000-0000000000a1', 'CONVERSATION_TAKEOVER', null, 'own-takeover-a1')$$,
  'seller A takes over an AI-transferred conversation of A'
);
select extensions.is(
  public.eva_conversation_human_send_allowed('64000000-0000-4000-8000-0000000000a1'),
  true,
  'after the takeover seller A can answer by the Inbox'
);
select extensions.lives_ok(
  $$select public.eva_conversation_return_to_ai('64000000-0000-4000-8000-0000000000a1', 'Cliente vai pensar', 'FOLLOW_UP', 'EVA retoma amanhã', null, 'own-return-a1')$$,
  'seller A returns the conversation to the AI'
);
select extensions.is(
  (select status from public.conversations where id = '64000000-0000-4000-8000-0000000000a1'),
  'active',
  'a transferred conversation goes back to active, the status the AI answers'
);
select extensions.is(
  (select agent_paused from public.conversations where id = '64000000-0000-4000-8000-0000000000a1'),
  false,
  'the AI is no longer paused'
);
select extensions.throws_ok(
  $$select public.eva_conversation_return_to_ai('64000000-0000-4000-8000-0000000000a1', 'de novo', 'FOLLOW_UP', 'nada', null, 'own-return-a1-again')$$,
  'P0001', 'Conversation is not under human control',
  'returning twice raises a valid SQLSTATE with the real message'
);
select extensions.lives_ok(
  $$select public.eva_conversation_takeover('64000000-0000-4000-8000-0000000000a2', 'CONVERSATION_TAKEOVER', null, 'own-takeover-a2')$$,
  'seller A takes over a closed conversation'
);
select extensions.lives_ok(
  $$select public.eva_conversation_return_to_ai('64000000-0000-4000-8000-0000000000a2', 'Encerrada', 'CLOSED', 'nada', null, 'own-return-a2')$$,
  'and returns it'
);
select extensions.is(
  (select status from public.conversations where id = '64000000-0000-4000-8000-0000000000a2'),
  'closed',
  'a closed conversation is not reopened by the return'
);

-- ── 3. Proposal quote needs membership of the company ────────────────────────────────────
select extensions.is(
  (public.eva_seller_proposal_quote('24000000-0000-4000-8000-00000000000a', 'PERSON', 'FAMILY', null)->>'monthlyAmountCents')::bigint,
  8990::bigint,
  'seller A quotes in company A'
);
select set_config('request.jwt.claim.sub', '14000000-0000-4000-8000-00000000000b', true);
select set_config('request.jwt.claims', '{"sub":"14000000-0000-4000-8000-00000000000b","role":"authenticated"}', true);
select extensions.throws_ok(
  $$select public.eva_seller_proposal_quote('24000000-0000-4000-8000-00000000000a', 'PERSON', 'FAMILY', null)$$,
  '42501', 'sales_proposal_not_allowed',
  'a seller of company B cannot read the price table of company A'
);

-- ── 4. An owner edit keeps the seller and is recorded ────────────────────────────────────
select set_config('request.jwt.claim.sub', '14000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"14000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);
select extensions.lives_ok(
  $$select public.eva_seller_proposal_save('24000000-0000-4000-8000-00000000000a', jsonb_build_object(
    'leadId', '84000000-0000-4000-8000-0000000000d1', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725', 'send', true))$$,
  'seller A sends a proposal on an own lead'
);
select set_config('request.jwt.claim.sub', '14000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"14000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select extensions.lives_ok(
  $$select public.eva_seller_proposal_save('24000000-0000-4000-8000-00000000000a', jsonb_build_object(
    'leadId', '84000000-0000-4000-8000-0000000000d1', 'customerKind', 'PERSON', 'planCode', 'FAMILY',
    'holderCpf', '52998224725', 'send', true))$$,
  'the owner edits that proposal'
);
select extensions.is(
  (select seller_user_id from private.eva_sales_proposals
    where lead_id = '84000000-0000-4000-8000-0000000000d1' and status = 'SENT'),
  '14000000-0000-4000-8000-00000000000a'::uuid,
  'the sale stays with seller A after the owner edit'
);
select extensions.ok(
  exists (
    select 1 from public.eva_event_ledger
    where event_type = 'sales.proposal.edited'
      and actor_user_id = '14000000-0000-4000-8000-0000000000c1'
      and payload->>'editorUserId' = '14000000-0000-4000-8000-0000000000c1'
      and payload->>'sellerUserId' = '14000000-0000-4000-8000-00000000000a'
      and (payload->>'editedByOther')::boolean
  ),
  'the ledger records who edited and for which seller'
);
select extensions.lives_ok(
  $$select public.eva_seller_proposal_save('24000000-0000-4000-8000-00000000000a', jsonb_build_object(
    'leadId', '84000000-0000-4000-8000-0000000000d2', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '52998224725'))$$,
  'the owner creates a proposal on a lead of seller A'
);
select extensions.is(
  (select seller_user_id from private.eva_sales_proposals where lead_id = '84000000-0000-4000-8000-0000000000d2'),
  '14000000-0000-4000-8000-00000000000a'::uuid,
  'a proposal the owner creates is credited to the lead''s seller'
);

-- ── 5. Phone identities and duplicates use digits only ───────────────────────────────────
reset role;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('84000000-0000-4000-8000-0000000000f1', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Formatado', '+55 (41) 99999-0000'),
  ('84000000-0000-4000-8000-0000000000f2', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Só dígitos', '5541999990000');
select extensions.is(
  (select canonical_value from public.crm_lead_identities
    where empresa_id = '24000000-0000-4000-8000-00000000000a' and kind = 'phone'
      and lead_id = '84000000-0000-4000-8000-0000000000f1'),
  '5541999990000',
  'a formatted phone is stored as digits only'
);
select set_config('request.jwt.claim.sub', '14000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"14000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);
select extensions.ok(
  exists (
    select 1 from public.crm_find_lead_duplicates('84000000-0000-4000-8000-0000000000f1') duplicate
    where duplicate.lead_id = '84000000-0000-4000-8000-0000000000f2' and 'phone' = any(duplicate.matched_on)
  ),
  '"+55 (41) 99999-0000" and "5541999990000" are found as the same phone'
);

-- Backfill of identities written by the old regex: preview, apply, idempotent, never deletes.
select set_config('request.jwt.claims', '', true);
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('84000000-0000-4000-8000-0000000000f3', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Legado', '55 (41) 98888-7777'),
  ('84000000-0000-4000-8000-0000000000f4', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Legado colisão', '55 41 99999-0000'),
  ('84000000-0000-4000-8000-0000000000f5', '24000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Sem identidade', '(41) 97777-6666');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('24000000-0000-4000-8000-00000000000a', '84000000-0000-4000-8000-0000000000f3', 'phone', '55 (41) 98888-7777', '55 (41) 98888-7777'),
  ('24000000-0000-4000-8000-00000000000a', '84000000-0000-4000-8000-0000000000f4', 'phone', '55 41 99999-0000', '55 41 99999-0000');
set local session_replication_role = origin;

select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_crm_phone_identity_backfill_20261019(uuid,boolean,integer)', 'EXECUTE'),
  'the browser cannot run the identity backfill'
);
create temp table backfill_runs as
select 'preview' as run, private.eva_crm_phone_identity_backfill_20261019('24000000-0000-4000-8000-00000000000a') as result;
select extensions.is((select (result->>'normalized')::integer from backfill_runs where run = 'preview'), 1,
  'preview finds the one legacy identity to normalize');
select extensions.is((select (result->>'collisions')::integer from backfill_runs where run = 'preview'), 1,
  'preview counts the legacy identity whose digits already exist');
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities where canonical_value = '55 (41) 98888-7777'), 1,
  'preview changes nothing');
insert into backfill_runs
select 'apply', private.eva_crm_phone_identity_backfill_20261019('24000000-0000-4000-8000-00000000000a', true);
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities
    where empresa_id = '24000000-0000-4000-8000-00000000000a' and canonical_value = '5541988887777'), 1,
  'apply rewrites the legacy identity as digits');
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities
    where empresa_id = '24000000-0000-4000-8000-00000000000a' and canonical_value = '41977776666'), 1,
  'apply creates the missing identity of a lead without one');
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities where canonical_value = '55 41 99999-0000'), 1,
  'a collision is left in place, never deleted');
insert into backfill_runs
select 'again', private.eva_crm_phone_identity_backfill_20261019('24000000-0000-4000-8000-00000000000a', true);
select extensions.is(
  (select (result->>'normalized')::integer + (result->>'inserted')::integer from backfill_runs where run = 'again'), 0,
  'a second apply has nothing left to do');

select * from extensions.finish();
rollback;
