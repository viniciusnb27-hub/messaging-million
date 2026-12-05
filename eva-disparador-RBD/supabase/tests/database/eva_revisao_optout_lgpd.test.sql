-- Revisão 25/10/2026 (itens 3, 4, 5, 12, 14, 16, 22): quem pediu para sair não recebe mensagem.
-- Migrations 20261026430000 e 20261026430100. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Fixtures ────────────────────────────────────────────────────────────────────────────
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('cb000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated',
   'revisao.owner@example.invalid', now(), now());
insert into public.profiles(id, name, active) values
  ('cb000000-0000-4000-8000-0000000000a1', 'Dona sintética', true);
insert into public.crm_empresas(id, name, slug) values
  ('cb100000-0000-4000-8000-000000000001', 'Empresa sintética da revisão', 'revisao-optout-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('cb100000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-0000000000a1', 'admin', true);
insert into public.agents(id, user_id, name, status) values
  ('cb200000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-0000000000a1', 'Agente sintético', 'active');
insert into public.devices(id, user_id, name, instance_name, status) values
  ('cb300000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-0000000000a1', 'Chip sintético',
   'revisao-chip', 'connected');

set local session_replication_role = replica;
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('cb300000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('cb150000-0000-4000-8000-000000000001', 'Funil sintético', 'cb000000-0000-4000-8000-0000000000a1', 0,
   'cb100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('cb160000-0000-4000-8000-000000000001', 'cb150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   'cb100000-0000-4000-8000-000000000001');
-- Lead 1: telefone gravado SÓ com o número nacional (sem 55), como um cadastro antigo.
-- Lead 2: lead da captação (item 5). Lead 3: lead comum (atestado do operador, como hoje).
-- Lead 4: tem e-mail (item 22).
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  primary_email, position, routing_source) values
  ('cb400000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001',
   'cb150000-0000-4000-8000-000000000001', 'cb160000-0000-4000-8000-000000000001', 'Lead um',
   '5541988880001', null, 0, null),
  ('cb400000-0000-4000-8000-000000000002', 'cb100000-0000-4000-8000-000000000001',
   'cb150000-0000-4000-8000-000000000001', 'cb160000-0000-4000-8000-000000000001', 'Lead captação',
   '5541988880002', null, 1, 'eva_captacao'),
  ('cb400000-0000-4000-8000-000000000003', 'cb100000-0000-4000-8000-000000000001',
   'cb150000-0000-4000-8000-000000000001', 'cb160000-0000-4000-8000-000000000001', 'Lead comum',
   '5541988880003', null, 2, null),
  ('cb400000-0000-4000-8000-000000000004', 'cb100000-0000-4000-8000-000000000001',
   'cb150000-0000-4000-8000-000000000001', 'cb160000-0000-4000-8000-000000000001', 'Lead e-mail',
   null, 'Pessoa@Example.invalid', 3, null);
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('cb100000-0000-4000-8000-000000000001', 'cb400000-0000-4000-8000-000000000001', 'phone',
   '41988880001', '41988880001'),
  ('cb100000-0000-4000-8000-000000000001', 'cb400000-0000-4000-8000-000000000004', 'email',
   'pessoa@example.invalid', 'Pessoa@Example.invalid');
set local session_replication_role = origin;

-- ── 1. Privilégios ──────────────────────────────────────────────────────────────────────
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_whatsapp_contact_blocked(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_whatsapp_contact_blocked(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_contact_blocked(uuid,text)', 'EXECUTE'),
  'the contact-blocked check is service_role only');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_crm_record_api_optout(uuid,uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_crm_record_api_optout(uuid,uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_crm_record_api_optout(uuid,uuid,text,text,text)', 'EXECUTE'),
  'the API opt-out writer is service_role only');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_email_unsubscribe_to_crm(uuid,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_email_unsubscribe_to_crm(uuid,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_email_unsubscribe_to_crm(uuid,uuid,text,text)', 'EXECUTE'),
  'the e-mail unsubscribe writer is service_role only');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_contact_whatsapp_blocked(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_phone_variants(text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_followup_candidates_raw(integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_followup_candidates_raw(integer)', 'EXECUTE'),
  'the private helpers are not callable by the browser');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_followup_candidates(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_followup_candidates(integer)', 'EXECUTE'),
  'follow-up candidates stay service_role only');

-- ── 2. Formas do telefone ───────────────────────────────────────────────────────────────
select extensions.ok(
  private.eva_phone_variants('+55 (41) 98888-0001') @> array['5541988880001', '41988880001'],
  'the variants cover the canonical and the national forms');
select extensions.is(cardinality(private.eva_phone_variants('')), 0, 'an empty phone has no variants');

-- ── 3. Opt-out pela API grava a supressão (sem 42P10) e é idempotente ───────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.lives_ok(
  $$select public.eva_crm_record_api_optout('cb100000-0000-4000-8000-000000000001',
      'cb400000-0000-4000-8000-000000000001', 'whatsapp', 'descadastro recebido pela API', 'api_test')$$,
  'the API opt-out is recorded');
select extensions.lives_ok(
  $$select public.eva_crm_record_api_optout('cb100000-0000-4000-8000-000000000001',
      'cb400000-0000-4000-8000-000000000001', 'whatsapp', 'descadastro recebido pela API', 'api_test')$$,
  'the same opt-out again is a no-op');
select extensions.throws_ok(
  $$select public.eva_crm_record_api_optout('cb100000-0000-4000-8000-000000000001',
      'cb400000-0000-4000-8000-000000000001', 'sms', 'x', 'api_test')$$,
  '22023', null, 'only whatsapp and email are accepted');
reset role;
select extensions.is(
  (select count(*)::int from public.crm_contact_suppressions
    where empresa_id = 'cb100000-0000-4000-8000-000000000001'
      and lead_id = 'cb400000-0000-4000-8000-000000000001' and channel = 'whatsapp' and active),
  1, 'exactly one active suppression for the lead and channel');
select extensions.is(
  (select preference from public.crm_contact_preferences
    where lead_id = 'cb400000-0000-4000-8000-000000000001' and channel = 'whatsapp'),
  'opted_out', 'the lead preference is opted_out');

-- ── 4. Bloqueio por telefone, em qualquer forma ─────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', '5541988880001'),
  true, 'the suppressed phone is blocked');
select extensions.is(
  public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', '+55 (41) 98888-0001'),
  true, 'and so is the same phone written another way');
select extensions.is(
  public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', '41988880001'),
  true, 'and the national form');
select extensions.is(
  public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', '5541988889999'),
  false, 'another phone is not blocked');
select extensions.is(
  public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', 'sem número'),
  true, 'a phone that cannot be read fails closed');
reset role;
set local role anon;
select extensions.throws_ok(
  $$select public.eva_whatsapp_contact_blocked('cb100000-0000-4000-8000-000000000001', '5541988880001')$$,
  '42501', null, 'anon cannot ask');
reset role;

-- ── 5. Opt-out recebido pelo WhatsApp acha o lead gravado só com o número nacional ──────
select extensions.is(
  (public.eva_record_unrouted_inbound_optout('cb300000-0000-4000-8000-000000000001',
     '5541988880001', 'Pediu para sair', 'revisao_test', repeat('a', 64)) ->> 'lead_id'),
  'cb400000-0000-4000-8000-000000000001',
  'the inbound opt-out finds the lead stored in another phone form');

-- ── 6. Follow-up: quem tem supressão sai da lista de candidatos ─────────────────────────
set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, contact_number, contact_name, empresa_id,
  last_message_at, created_at) values
  ('cb500000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001',
   'cb300000-0000-4000-8000-000000000001', '5541999990001', 'Maria Silva',
   'cb100000-0000-4000-8000-000000000001', now() - interval '2 hours', now() - interval '3 hours'),
  ('cb500000-0000-4000-8000-000000000002', 'cb200000-0000-4000-8000-000000000001',
   'cb300000-0000-4000-8000-000000000001', '5541988880001', 'Lead um',
   'cb100000-0000-4000-8000-000000000001', now() - interval '2 hours', now() - interval '3 hours');
insert into public.messages(conversation_id, role, content, created_at) values
  ('cb500000-0000-4000-8000-000000000001', 'user', 'Oi', now() - interval '150 minutes'),
  ('cb500000-0000-4000-8000-000000000001', 'assistant', 'Olá! Como posso ajudar?', now() - interval '149 minutes'),
  ('cb500000-0000-4000-8000-000000000002', 'user', 'Oi', now() - interval '150 minutes'),
  ('cb500000-0000-4000-8000-000000000002', 'assistant', 'Olá! Como posso ajudar?', now() - interval '149 minutes');
set local session_replication_role = origin;
insert into private.eva_followup_settings(empresa_id, enabled, business_start, business_end, business_days)
values ('cb100000-0000-4000-8000-000000000001', true, '00:00', '23:59', '{1,2,3,4,5,6,7}');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select string_agg(conv_id::text, ',' order by conv_id) from public.eva_followup_candidates(50)),
  'cb500000-0000-4000-8000-000000000001',
  'the suppressed conversation is not a follow-up candidate, the other one is');
reset role;

-- ── 7. Descadastro de e-mail chega ao CRM ───────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_email_unsubscribe_to_crm('cb100000-0000-4000-8000-000000000001',
    'cb400000-0000-4000-8000-000000000004', ' PESSOA@example.invalid ', 'email_unsubscribe'),
  1, 'one lead is reached by the unsubscribe');
reset role;
select extensions.is(
  (select count(*)::int from public.crm_contact_suppressions
    where empresa_id = 'cb100000-0000-4000-8000-000000000001'
      and lead_id = 'cb400000-0000-4000-8000-000000000004' and channel = 'email' and active),
  1, 'the e-mail suppression exists in the CRM');
select extensions.is(
  (select preference from public.crm_contact_preferences
    where lead_id = 'cb400000-0000-4000-8000-000000000004' and channel = 'email'),
  'opted_out', 'and the e-mail preference is opted_out');

-- ── 8. Consentimento com evidência (item 5) ─────────────────────────────────────────────
insert into public.crm_contact_preferences(empresa_id, lead_id, channel, preference, legal_basis, source,
  captured_at, evidence) values
  ('cb100000-0000-4000-8000-000000000001', 'cb400000-0000-4000-8000-000000000002', 'whatsapp', 'opted_in',
   'consent', 'eva_captacao_form', '2026-10-20 12:00:00+00',
   '{"consent_at": "2026-10-20T12:00:00Z", "phone_confirmed": false}'::jsonb);
select extensions.is(
  (select concat_ws('|', preference, legal_basis, source, (captured_at = '2026-10-20 12:00:00+00')::text)
     from public.crm_contact_preferences
    where lead_id = 'cb400000-0000-4000-8000-000000000002' and channel = 'whatsapp'),
  'opted_in|consent|eva_captacao_form|true',
  'a consent with evidence keeps its source, legal basis and real time');

insert into public.crm_contact_preferences(empresa_id, lead_id, channel, preference) values
  ('cb100000-0000-4000-8000-000000000001', 'cb400000-0000-4000-8000-000000000002', 'email', 'unknown');
select extensions.is(
  (select preference from public.crm_contact_preferences
    where lead_id = 'cb400000-0000-4000-8000-000000000002' and channel = 'email'),
  'unknown', 'a captured lead without consent stays unknown');

insert into public.crm_contact_preferences(empresa_id, lead_id, channel, preference) values
  ('cb100000-0000-4000-8000-000000000001', 'cb400000-0000-4000-8000-000000000003', 'whatsapp', 'unknown');
select extensions.is(
  (select source from public.crm_contact_preferences
    where lead_id = 'cb400000-0000-4000-8000-000000000003' and channel = 'whatsapp'),
  'operator_attestation_eva_ingress_20260907',
  'the operator default for ordinary leads is unchanged (business decision, pending)');

select extensions.ok(
  position('do nothing' in lower(pg_get_functiondef('private.eva_default_campaign_consent_for_lead()'::regprocedure))) > 0
  and position('on conflict (empresa_id, lead_id, channel) do update'
    in lower(pg_get_functiondef('private.eva_default_campaign_consent_for_lead()'::regprocedure))) = 0,
  'the lead trigger never overwrites an existing preference');

-- ── 9. Formulário: número não confirmado (item 16) ──────────────────────────────────────
select extensions.ok(
  position('awaiting_confirmation' in pg_get_functiondef(
    'public.eva_lead_intake_submit(text,text,jsonb,text)'::regprocedure)) > 0
  and position('phoneday:' in pg_get_functiondef(
    'public.eva_lead_intake_submit(text,text,jsonb,text)'::regprocedure)) > 0,
  'the form path waits for confirmation and has a per-phone daily limit');
select extensions.ok(
  exists (select 1 from pg_constraint
           where conrelid = 'public.crm_lead_acquisition_touches'::regclass
             and pg_get_constraintdef(oid) like '%awaiting_confirmation%'),
  'awaiting_confirmation is an accepted first-touch state');

select * from extensions.finish();
rollback;
