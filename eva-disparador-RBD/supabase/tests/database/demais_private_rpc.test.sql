-- Service-role RPCs of elevenlabs-voice-control, eva-public-data and
-- eva-public-data-config (20261020230200). Synthetic data only, rolled back.
begin;

create extension if not exists pgtap with schema extensions;

select plan(21);

select ok(
  (
    select bool_and(
      has_function_privilege('service_role', signature, 'EXECUTE')
      and not has_function_privilege('anon', signature, 'EXECUTE')
      and not has_function_privilege('authenticated', signature, 'EXECUTE')
    )
    from unnest(array[
      'public.eva_voice_egress_prepare_for_actor(uuid,uuid,uuid,text,text,integer,text)',
      'public.eva_voice_egress_arm_for_actor(uuid,uuid,text,text)',
      'public.eva_voice_egress_revoke_for_actor(uuid,uuid,text)'
    ]) signature
  ),
  'voice control wrappers are service_role only'
);
select ok(
  (
    select bool_and(
      has_function_privilege('service_role', signature, 'EXECUTE')
      and not has_function_privilege('anon', signature, 'EXECUTE')
      and not has_function_privilege('authenticated', signature, 'EXECUTE')
    )
    from unnest(array[
      'public.eva_public_data_record_provenance(jsonb)',
      'public.eva_public_data_store_cache(jsonb)',
      'public.eva_public_data_provider_config_read(uuid)',
      'public.eva_public_data_provider_config_save(uuid,jsonb,uuid)',
      'public.eva_service_is_c_level_owner(uuid)',
      'public.eva_voice_library_pending_items(uuid)',
      'public.eva_voice_library_record_render(uuid,text,text,text,text,text,text,integer,uuid)'
    ]) signature
  ),
  'public data RPCs are service_role only'
);
select is(
  (
    select count(*)::integer
    from pg_proc proc
    where proc.pronamespace = 'public'::regnamespace
      and proc.proname in (
        'eva_voice_egress_prepare_for_actor', 'eva_voice_egress_arm_for_actor',
        'eva_voice_egress_revoke_for_actor', 'eva_public_data_record_provenance',
        'eva_public_data_store_cache', 'eva_public_data_provider_config_read',
        'eva_public_data_provider_config_save', 'eva_service_is_c_level_owner',
        'eva_voice_library_pending_items', 'eva_voice_library_record_render'
      )
      and proc.prosecdef
      and proc.proconfig @> array['search_path=""']
  ),
  10,
  'every RPC is SECURITY DEFINER with an empty search_path'
);

set local role authenticated;
select throws_ok(
  $$ select public.eva_public_data_provider_config_read(gen_random_uuid()) $$,
  '42501',
  null,
  'a browser session cannot read the provider settings directly'
);
reset role;

-- The voice wrappers keep the private service_role gate (auth.role()).
set local role service_role;
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select throws_ok(
  $$ select public.eva_voice_egress_revoke_for_actor(gen_random_uuid(), gen_random_uuid(), 'teste') $$,
  '42501',
  'service_role_required',
  'the wrapper still requires the service_role JWT checked by the private function'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok(
  $$ select public.eva_public_data_record_provenance(jsonb_build_object(
    'evidence_id', 'demais-rpc-evidence-1',
    'empresa_id', 'de0a0000-0000-4000-8000-000000000001',
    'capability', 'company.cnpj.lookup',
    'subject_hash', repeat('a', 64),
    'source_class', 'YATTA_INTERNAL_AUTHORITATIVE',
    'source_id', 'YATTA_COFRE_CNPJ',
    'authority', 'cofre',
    'retrieved_at', '2026-10-19T10:00:00Z',
    'fresh_until', '2026-10-20T10:00:00Z',
    'normalization_version', 'trusted-public-data.v1',
    'confidence', 'AUTHORITATIVE_SOURCE_PROXY',
    'trace_id', 'trace-1',
    'conflicts', '[]'::jsonb,
    'warnings', '[]'::jsonb
  )) $$,
  'a provenance receipt is recorded'
);
select lives_ok(
  $$ select public.eva_public_data_record_provenance(jsonb_build_object(
    'evidence_id', 'demais-rpc-evidence-1',
    'empresa_id', 'de0a0000-0000-4000-8000-000000000001',
    'capability', 'company.cnpj.lookup',
    'subject_hash', repeat('a', 64),
    'source_class', 'YATTA_INTERNAL_AUTHORITATIVE',
    'source_id', 'YATTA_COFRE_CNPJ',
    'authority', 'cofre',
    'retrieved_at', '2026-10-19T10:00:00Z',
    'fresh_until', '2026-10-21T10:00:00Z',
    'normalization_version', 'trusted-public-data.v1',
    'confidence', 'AUTHORITATIVE_SOURCE_PROXY',
    'trace_id', 'trace-2',
    'conflicts', '[]'::jsonb,
    'warnings', '["late"]'::jsonb
  )) $$,
  'the same evidence id upserts instead of failing'
);
select lives_ok(
  $$ select public.eva_public_data_store_cache(jsonb_build_object(
    'empresa_id', 'de0a0000-0000-4000-8000-000000000001',
    'capability', 'company.cnpj.lookup',
    'subject_hash', repeat('a', 64),
    'normalized_value', '{"razaoSocial":"Sintetica"}'::jsonb,
    'evidence_id', 'demais-rpc-evidence-1',
    'source_id', 'YATTA_COFRE_CNPJ',
    'retrieved_at', '2026-10-19T10:00:00Z',
    'fresh_until', '2026-10-20T10:00:00Z',
    'stale_until', null,
    'updated_at', '2026-10-19T10:00:00Z'
  )) $$,
  'a normalized value is cached'
);
select lives_ok(
  $$ select public.eva_public_data_store_cache(jsonb_build_object(
    'empresa_id', 'de0a0000-0000-4000-8000-000000000001',
    'capability', 'company.cnpj.lookup',
    'subject_hash', repeat('a', 64),
    'normalized_value', '{"razaoSocial":"Sintetica 2"}'::jsonb,
    'evidence_id', 'demais-rpc-evidence-1',
    'source_id', 'YATTA_COFRE_CNPJ',
    'retrieved_at', '2026-10-19T11:00:00Z',
    'fresh_until', '2026-10-20T11:00:00Z',
    'stale_until', null,
    'updated_at', '2026-10-19T11:00:00Z'
  )) $$,
  'the same subject upserts the cache'
);
select is(
  public.eva_public_data_provider_config_read('de0a0000-0000-4000-8000-000000000001'),
  null::jsonb,
  'an operation without settings reads null (the Edge applies the defaults)'
);
reset role;

select is(
  (
    select row(provenance.trace_id, provenance.warnings::text, cache.normalized_value->>'razaoSocial')::text
    from private.eva_public_data_provenance provenance
    join private.eva_public_data_cache cache on cache.evidence_id = provenance.evidence_id
    where provenance.evidence_id = 'demais-rpc-evidence-1'
  ),
  '(trace-2,"[""late""]","Sintetica 2")',
  'provenance and cache keep the newest values for their natural keys'
);

set local role service_role;
select is(
  public.eva_public_data_provider_config_save(
    'de0a0000-0000-4000-8000-000000000001',
    '{"provider_id":"BRASILAPI","mode":"CACHE_ONLY","timeout_ms":5000,"max_retries":1,"circuit_failure_threshold":4,"circuit_cooldown_seconds":60,"stale_cache_allowed":false,"kill_switch_reason":"teste"}'::jsonb,
    null
  ) - 'updated_at',
  '{"provider_id":"BRASILAPI","mode":"CACHE_ONLY","timeout_ms":5000,"max_retries":1,"circuit_failure_threshold":4,"circuit_cooldown_seconds":60,"stale_cache_allowed":false,"kill_switch_reason":"teste"}'::jsonb,
  'the first save creates the settings (endpoint_origin is filled by the RPC)'
);
select is(
  public.eva_public_data_provider_config_save(
    'de0a0000-0000-4000-8000-000000000001',
    '{"mode":"DISABLED","timeout_ms":8000,"max_retries":2,"circuit_failure_threshold":3,"circuit_cooldown_seconds":30,"stale_cache_allowed":true,"kill_switch_reason":null}'::jsonb,
    null
  )->>'mode',
  'DISABLED',
  'a second save updates the same row'
);
select is(
  public.eva_public_data_provider_config_read('de0a0000-0000-4000-8000-000000000001') - 'updated_at',
  '{"provider_id":"BRASILAPI","mode":"DISABLED","timeout_ms":8000,"max_retries":2,"circuit_failure_threshold":3,"circuit_cooldown_seconds":30,"stale_cache_allowed":true,"kill_switch_reason":null}'::jsonb,
  'the saved settings are read back'
);
select throws_ok(
  $$ select public.eva_public_data_provider_config_save('de0a0000-0000-4000-8000-000000000001', '{"mode":"LIVE_WRITE","timeout_ms":5000,"max_retries":1,"circuit_failure_threshold":4,"circuit_cooldown_seconds":60,"stale_cache_allowed":true}'::jsonb, null) $$,
  '23514',
  null,
  'the table checks still reject an unknown mode'
);
reset role;

-- C-Level owner check and voice library.
insert into public.eva_products (id, code, name, status)
values ('de0a0000-0000-4000-8000-000000000002', 'DEMAIS_RPC_FIXTURE', 'Demais RPC fixture', 'active');
insert into private.eva_product_voice_response_library (
  id, product_id, intent_code, category, question, approved_text, source_version, content_sha256
) values
  ('de0a0000-0000-4000-8000-000000000011', 'de0a0000-0000-4000-8000-000000000002', 'preco_plano', 'vendas', 'Quanto custa?', 'O plano custa pouco.', 'v1', repeat('b', 64)),
  ('de0a0000-0000-4000-8000-000000000012', 'de0a0000-0000-4000-8000-000000000002', 'como_funciona', 'vendas', 'Como funciona?', 'Funciona pelo celular.', 'v1', repeat('c', 64));

set local role service_role;
select is(
  public.eva_service_is_c_level_owner(gen_random_uuid()),
  false,
  'a user that is not the audited C-Level owner is denied'
);
select is(
  (select jsonb_agg(item->>'intent_code') from jsonb_array_elements(public.eva_voice_library_pending_items('de0a0000-0000-4000-8000-000000000002')) item),
  '["como_funciona", "preco_plano"]'::jsonb,
  'pending approved items come ordered by intent code'
);
select is(
  public.eva_voice_library_record_render(
    'de0a0000-0000-4000-8000-000000000012', 'ready', null, 'voice-1', 'model-1',
    'MOBIMEDICAL/como_funciona/x.ogg', repeat('d', 64), 1024, null
  ),
  true,
  'a ready render is recorded'
);
select is(
  public.eva_voice_library_record_render('de0a0000-0000-4000-8000-000000000011', 'failed', 'storage_upload_failed'),
  true,
  'a failed render keeps its code'
);
select is(
  (select jsonb_agg(item->>'intent_code') from jsonb_array_elements(public.eva_voice_library_pending_items('de0a0000-0000-4000-8000-000000000002')) item),
  '["preco_plano"]'::jsonb,
  'a ready item leaves the pending list and a failed one stays'
);
select throws_ok(
  $$ select public.eva_voice_library_record_render(gen_random_uuid(), 'generating') $$,
  '22023',
  'voice_library_status_invalid',
  'only failed or ready results are recorded'
);
reset role;

select * from finish();

rollback;
