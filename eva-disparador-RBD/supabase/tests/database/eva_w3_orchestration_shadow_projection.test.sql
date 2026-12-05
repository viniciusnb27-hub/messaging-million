begin;

create extension if not exists pgtap with schema extensions;
select plan(19);

select has_function(
  'public',
  'eva_orchestration_shadow_conversation_snapshot',
  array['uuid', 'uuid'],
  'W3 exposes exactly one tenant-scoped orchestration SHADOW projection'
);
select ok(
  has_function_privilege(
    'authenticated',
    'public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid)',
    'execute'
  ),
  'authenticated callers can use the governed read projection'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid)',
    'execute'
  ),
  'anonymous callers cannot use the orchestration projection'
);
select ok(
  not has_table_privilege('authenticated', 'public.eva_orchestrator_shadow_traces', 'SELECT'),
  'browser callers still cannot read raw shadow traces'
);
select ok(
  not coalesce(
    has_table_privilege(
      'authenticated',
      to_regclass('public.agent_handoff_jobs'),
      'INSERT'
    ),
    false
  ),
  'browser callers cannot enqueue handoffs through the projection when the optional authority exists'
);

create temporary table w3_definition as
select lower(pg_get_functiondef(
  'public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid)'::regprocedure
)) as definition;

select ok(position('security definer' in (select definition from w3_definition)) > 0, 'projection is security definer');
select ok(
  position('search_path' in (select definition from w3_definition)) > 0
  and position('pg_catalog' in (select definition from w3_definition)) > 0
  and position('public' in (select definition from w3_definition)) > 0
  and position('private' in (select definition from w3_definition)) > 0,
  'projection pins search path'
);
select ok(position('private.eva_has_capability(p_empresa_id, ''orchestration.read'', v_user)' in (select definition from w3_definition)) > 0, 'projection requires tenant-scoped orchestration read capability');
select ok(position('conversation.empresa_id = p_empresa_id' in (select definition from w3_definition)) > 0, 'projection tenant-scopes the conversation');
select ok(position('trace.tenant_id = p_empresa_id' in (select definition from w3_definition)) > 0, 'projection tenant-scopes shadow traces');
select ok(position('to_regclass(''public.agent_handoff_jobs'') is not null' in (select definition from w3_definition)) > 0, 'projection discovers optional handoff authority without a static table dependency');
select ok(position('execute $handoff$' in (select definition from w3_definition)) > 0, 'projection reads handoff authority dynamically when it is available');
select ok(position('handoff_authority_unavailable' in (select definition from w3_definition)) > 0, 'projection returns explicit unavailability when the handoff authority is absent');
select ok(position('human_takeover_supersedes_ai' in (select definition from w3_definition)) > 0, 'projection carries the human-control policy marker');
select ok(position('observe_summarize_suggest_only' in (select definition from w3_definition)) > 0, 'projection keeps AI in observation mode under human control');
select ok(position('''externaleffects'', false' in (select definition from w3_definition)) > 0, 'projection declares external effects false');
select ok(position('message_fingerprint' in (select definition from w3_definition)) = 0, 'projection never exposes a shadow message fingerprint');
select ok(position('insert into' in (select definition from w3_definition)) = 0, 'projection cannot insert jobs or records');
select ok(position('update public.' in (select definition from w3_definition)) = 0, 'projection cannot update runtime authority');

select * from finish();
rollback;
