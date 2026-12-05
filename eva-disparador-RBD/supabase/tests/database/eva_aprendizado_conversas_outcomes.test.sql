begin;

create extension if not exists pgtap with schema extensions;
select plan(18);

select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.aprendizado_conversas'),
  false,
  'the conversation-learning flag starts off'
);
select has_column('public', 'conversation_outcomes', 'reached_stage', 'outcomes can snapshot the reached stage');
select has_column('public', 'conversation_outcomes', 'lead_origin', 'outcomes can snapshot a known lead origin');
select has_column('public', 'conversation_outcomes', 'lead_segment', 'outcomes support a lead segment snapshot');
select has_column('public', 'conversation_outcomes', 'lead_city', 'outcomes support a lead city snapshot');
select ok(
  not has_function_privilege('anon', 'public.eva_conversation_terminal_outcomes_sync(timestamptz,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_terminal_outcomes_sync(timestamptz,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_conversation_terminal_outcomes_sync(timestamptz,integer)', 'EXECUTE'),
  'only service_role can run the terminal outcomes sync'
);

insert into auth.users(id, aud, role, email, encrypted_password, created_at, updated_at)
values ('12000000-0000-4000-8000-000000000081', 'authenticated', 'authenticated', 'outcomes-fixture@example.invalid', '', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active)
values ('12000000-0000-4000-8000-000000000081', 'Outcomes fixture', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active)
values ('22000000-0000-4000-8000-000000000081', 'Outcomes fixture', 'outcomes-fr12-fixture', true)
on conflict (id) do nothing;
insert into public.crm_empresa_members(empresa_id, user_id, role, active)
values ('22000000-0000-4000-8000-000000000081', '12000000-0000-4000-8000-000000000081', 'admin', true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('52000000-0000-4000-8000-000000000081', '12000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', 'Outcome fixture', 'prospecting', 'active')
on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id)
values ('72000000-0000-4000-8000-000000000081', 'Outcome fixture', '12000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
values ('73000000-0000-4000-8000-000000000081', '72000000-0000-4000-8000-000000000081', 'Qualified', '22000000-0000-4000-8000-000000000081');
insert into public.conversations(id, agent_id, empresa_id, contact_number, status, last_message_at, created_at)
values
  ('62000000-0000-4000-8000-000000000081', '52000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', 'synthetic:optout', 'closed', now(), now()),
  ('62000000-0000-4000-8000-000000000082', '52000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', 'synthetic:transfer', 'transferred', now(), now()),
  ('62000000-0000-4000-8000-000000000083', '52000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', 'synthetic:inactive', 'active', now() - interval '3 days', now() - interval '3 days'),
  ('62000000-0000-4000-8000-000000000084', '52000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', 'synthetic:snapshot-off', 'closed', now(), now());
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number)
values
  ('82000000-0000-4000-8000-000000000081', '22000000-0000-4000-8000-000000000081', '72000000-0000-4000-8000-000000000081', '73000000-0000-4000-8000-000000000081', '62000000-0000-4000-8000-000000000082', 'Synthetic lead', 'synthetic:transfer'),
  ('82000000-0000-4000-8000-000000000084', '22000000-0000-4000-8000-000000000081', '72000000-0000-4000-8000-000000000081', '73000000-0000-4000-8000-000000000081', '62000000-0000-4000-8000-000000000084', 'Snapshot off lead', 'synthetic:snapshot-off');
insert into public.crm_lead_origins(empresa_id, lead_id, source, external_id, attribution)
values
  ('22000000-0000-4000-8000-000000000081', '82000000-0000-4000-8000-000000000081', 'site', 'trem40-outcome-transfer', '{"city":"Campinas","segment":"small-business"}'),
  ('22000000-0000-4000-8000-000000000081', '82000000-0000-4000-8000-000000000084', 'site', 'trem40-outcome-snapshot-off', '{"city":"Campinas","segment":"small-business"}');
insert into public.messages(conversation_id, role, content, created_at)
values ('62000000-0000-4000-8000-000000000081', 'user', 'SAIR', now());

select set_config('request.jwt.claim.role', 'service_role', true);
select is(
  public.eva_conversation_terminal_outcomes_sync(now() - interval '10 days', 10),
  0,
  'the sync does nothing while the flag is off'
);
select is(
  public.eva_aprendizado_conversas_enabled('22000000-0000-4000-8000-000000000081'),
  false,
  'the service-only flag reader resolves the disabled default'
);
select ok(
  has_function_privilege('service_role', 'public.eva_aprendizado_conversas_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_aprendizado_conversas_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_aprendizado_conversas_enabled(uuid)', 'EXECUTE'),
  'only service_role can execute the flag reader'
);
insert into public.conversation_outcomes (empresa_id, conversation_id, outcome, source, idempotency_key)
values ('22000000-0000-4000-8000-000000000081', '62000000-0000-4000-8000-000000000084',
  'cancelled', 'manual', 'trem40-snapshot-flag-off');
select ok(
  (select lead_id is null and reached_stage is null and lead_origin is null
      and lead_segment is null and lead_city is null
     from public.conversation_outcomes where idempotency_key='trem40-snapshot-flag-off'),
  'the snapshot trigger leaves CRM attribution untouched while the flag is off'
);
insert into public.conversation_rule_signals(empresa_id, conversation_id, signal_key, severity, signal_count)
values ('22000000-0000-4000-8000-000000000081', '62000000-0000-4000-8000-000000000082', 'reply_error', 'high', 1);
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"12000000-0000-4000-8000-000000000081"}', true);
select is(
  (select count(*)::integer from public.conversation_rule_signals where empresa_id='22000000-0000-4000-8000-000000000081'),
  1,
  'an active company admin can read its own company signal'
);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"12000000-0000-4000-8000-000000000082"}', true);
select is(
  (select count(*)::integer from public.conversation_rule_signals where empresa_id='22000000-0000-4000-8000-000000000081'),
  0,
  'an authenticated non-member cannot read another company signal'
);
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.aprendizado_conversas';
select is(
  public.eva_conversation_terminal_outcomes_sync(now() - interval '10 days', 10),
  3,
  'the batch records opt-out, human transfer and 48-hour inactivity'
);
select is(
  (select count(*)::integer from public.conversation_outcomes where conversation_id in (
    '62000000-0000-4000-8000-000000000081',
    '62000000-0000-4000-8000-000000000082',
    '62000000-0000-4000-8000-000000000083'
  )),
  3,
  'one outcome is recorded per terminal conversation'
);
select is(
  (select reached_stage from public.conversation_outcomes where conversation_id = '62000000-0000-4000-8000-000000000082'),
  'Qualified',
  'the batch snapshots the lead stage'
);
select is(
  (select lead_origin || ':' || lead_segment || ':' || lead_city from public.conversation_outcomes where conversation_id = '62000000-0000-4000-8000-000000000082'),
  'site:small-business:Campinas',
  'the batch snapshots allowlisted attribution fields'
);
select is(
  (select array_agg(outcome || ':' || loss_reason order by outcome)
    from public.conversation_outcomes where conversation_id in (
      '62000000-0000-4000-8000-000000000081',
      '62000000-0000-4000-8000-000000000082',
      '62000000-0000-4000-8000-000000000083'
    )),
  array['inactive:no_response_48h', 'opt_out:opt_out', 'transferred:human_transfer']::text[],
  'the terminal reason is precise and message text is not stored'
);
select is(
  public.eva_conversation_terminal_outcomes_sync(now() - interval '10 days', 10),
  0,
  'retrying a completed batch is idempotent'
);

select * from finish();
rollback;
