begin;
-- CI copies this review-only suite into an ephemeral pgTAP directory after
-- applying the candidate as an untracked, local-only latest migration with
-- the workflow's pinned Supabase CLI.
create extension if not exists pgtap with schema extensions;
select plan(77);

select has_table('private','eva_academy_modules','Academy module catalog is private');
select has_table('private','eva_academy_lessons','Academy lesson catalog is private');
select has_table('private','eva_academy_module_progress','Academy module progress is private');
select has_table('private','eva_academy_lesson_progress','Academy lesson progress is private');
select has_table('private','eva_academy_import_batches','Academy import batches exist');
select has_table('private','eva_academy_import_stage_rows','Academy staging ledger exists');
select has_table('private','eva_academy_identity_link_ledger','Academy append-only identity ledger exists');
select has_function('public','eva_academy_my_progress',array['uuid'],'seller own-progress RPC exists');
select has_function('public','eva_academy_team_progress',array['uuid'],'supervisor team-progress RPC exists');
select has_function('public','eva_academy_company_progress',array['uuid'],'C-Level selected-company RPC exists');
select has_function('public','eva_academy_module',array['uuid','text'],'seller module-content RPC exists');
select has_function('public','eva_academy_lesson',array['uuid','uuid'],'seller lesson-content RPC exists');
select has_function('public','eva_academy_complete_lesson',array['uuid','uuid'],'seller idempotent completion RPC exists');
select has_function('private','eva_academy_verify_import_batch',array['uuid'],'import verifier exists');
select has_function('private','eva_academy_feature_enabled',array['uuid','uuid'],'Academy feature evaluator exists');
select has_function('private','eva_academy_learner_enabled',array['uuid','uuid'],'Academy learner gate exists');
select has_function('private','eva_academy_team_reader_enabled',array['uuid','uuid'],'Academy team-reader gate exists');
select has_function('private','eva_academy_company_reader_enabled',array['uuid','uuid'],'Academy company-reader gate exists');
select has_function('private','eva_academy_foundation_contract',array[]::text[],'Academy foundation contract exists');
select ok(not has_function_privilege('authenticated','private.eva_academy_foundation_contract()','EXECUTE'),'browser cannot inspect private import contract');
select ok(has_function_privilege('service_role','private.eva_academy_foundation_contract()','EXECUTE'),'service importer can inspect exact foundation contract');
select is(cardinality(private.eva_academy_foundation_source_entities()),34,'foundation contract contains all 34 authoritative entities');
select is(private.eva_academy_foundation_source_entities(),array[
  'academy_settings','admin_audit_logs','ai_generation_logs','compliance_events','conversation_reviews','crm_records',
  'game_achievements','game_analytics_events','game_missions','game_practice_attempts','game_profiles','game_session_events',
  'game_sessions','lead_access_logs','leads','lessons','product_prices','profiles','quiz_attempts','quiz_questions','quizzes',
  'rate_limit_buckets','schema_migrations','seller_game_achievements','seller_game_mission_progress','seller_lesson_progress',
  'seller_module_progress','seller_score_events','seller_training_plans','sellers','simulation_evaluations','simulation_sessions',
  'simulations','training_modules']::text[],'foundation entity order is fingerprint-stable');
select is(private.eva_academy_foundation_contract()->>'version','2.0.0','foundation version is explicit');
select is(private.eva_academy_foundation_contract()->>'fingerprint','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2','foundation fingerprint is explicit');
select is(private.eva_academy_foundation_contract()->'checksum'->>'version','sha256-canonical-hash-lf-v1','checksum algorithm version is explicit');
select is(private.eva_academy_foundation_contract()->'checksum'->>'emptySha256','e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855','empty entity checksum is SHA-256 empty');

select ok(not has_table_privilege('anon','private.eva_academy_modules','SELECT'),'anon cannot read Academy catalog');
select ok(not has_table_privilege('authenticated','private.eva_academy_module_progress','SELECT'),'browser cannot read raw learner progress');
select ok(not has_table_privilege('authenticated','private.eva_academy_import_stage_rows','SELECT'),'browser cannot read import staging/legacy payload');
select ok(not has_table_privilege('authenticated','private.eva_academy_identity_link_ledger','SELECT'),'browser cannot read identity linking evidence');
select ok(not has_function_privilege('anon','public.eva_academy_my_progress(uuid)','EXECUTE'),'anon cannot use seller progress RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_my_progress(uuid)','EXECUTE'),'authenticated user can use guarded seller RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_team_progress(uuid)','EXECUTE'),'authenticated supervisor can reach guarded team RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_company_progress(uuid)','EXECUTE'),'authenticated C-Level can reach guarded company RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_module(uuid,text)','EXECUTE'),'authenticated user can reach guarded module RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_lesson(uuid,uuid)','EXECUTE'),'authenticated user can reach guarded lesson RPC');
select ok(has_function_privilege('authenticated','public.eva_academy_complete_lesson(uuid,uuid)','EXECUTE'),'authenticated user can reach guarded completion RPC');
select ok(not has_function_privilege('authenticated','private.eva_academy_verify_import_batch(uuid)','EXECUTE'),'browser cannot verify/import legacy data');
select ok(has_function_privilege('service_role','private.eva_academy_verify_import_batch(uuid)','EXECUTE'),'service role can verify staged import');
select ok(not has_function_privilege('authenticated','private.eva_academy_progress_rollup(uuid,uuid[])','EXECUTE'),'browser cannot bypass scope rollup helper');
select ok(not has_function_privilege('authenticated','private.eva_academy_can_view_company(uuid,uuid)','EXECUTE'),'browser cannot call company-scope helper');
select ok(not has_function_privilege('authenticated','private.eva_academy_current_profile_id()','EXECUTE'),'browser cannot call identity-resolution helper');
select ok(not has_function_privilege('authenticated','private.eva_academy_feature_enabled(uuid,uuid)','EXECUTE'),'browser cannot bypass Academy feature gate');
select ok(not has_function_privilege('authenticated','private.eva_academy_learner_enabled(uuid,uuid)','EXECUTE'),'browser cannot bypass Academy learner gate');
select ok(not has_function_privilege('authenticated','private.eva_academy_team_reader_enabled(uuid,uuid)','EXECUTE'),'browser cannot bypass Academy team-reader gate');
select ok(not has_function_privilege('authenticated','private.eva_academy_company_reader_enabled(uuid,uuid)','EXECUTE'),'browser cannot bypass Academy company-reader gate');

-- Behaviour fixtures are deliberately transaction-local and use no real
-- identities. auth.uid() reads the Supabase JWT subject setting in local CI.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select fixture.id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
  fixture.email, 'not-used-in-tests', now(),
  '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
from (values
  ('00000000-0000-0000-0000-000000008811'::uuid,'local-8811@example.test'),
  ('00000000-0000-0000-0000-000000008812'::uuid,'local-8812@example.test'),
  ('00000000-0000-0000-0000-000000008813'::uuid,'local-8813@example.test'),
  ('00000000-0000-0000-0000-000000008814'::uuid,'local-8814@example.test'),
  ('00000000-0000-0000-0000-000000008815'::uuid,'local-8815@example.test'),
  ('00000000-0000-0000-0000-000000008816'::uuid,'local-8816@example.test'),
  ('00000000-0000-0000-0000-000000008817'::uuid,'local-8817@example.test'),
  ('00000000-0000-0000-0000-000000008818'::uuid,'local-8818@example.test'),
  ('00000000-0000-0000-0000-000000009811'::uuid,'central-9811@example.test'),
  ('00000000-0000-0000-0000-000000009812'::uuid,'central-9812@example.test'),
  ('00000000-0000-0000-0000-000000009813'::uuid,'central-9813@example.test'),
  ('00000000-0000-0000-0000-000000009814'::uuid,'central-9814@example.test'),
  ('00000000-0000-0000-0000-000000009815'::uuid,'central-9815@example.test'),
  ('00000000-0000-0000-0000-000000009816'::uuid,'central-9816@example.test'),
  ('00000000-0000-0000-0000-000000009817'::uuid,'central-9817@example.test'),
  ('00000000-0000-0000-0000-000000009818'::uuid,'central-9818@example.test')
) fixture(id,email);
insert into public.crm_empresas(id,name,slug,active) values
  ('00000000-0000-0000-0000-000000008801','Academy own','academy-own',true),
  ('00000000-0000-0000-0000-000000008802','Academy outside','academy-outside',true);
insert into public.profiles(id,name,active,central_user_id) values
  ('00000000-0000-0000-0000-000000008811','Academy seller',true,'00000000-0000-0000-0000-000000009811'),
  ('00000000-0000-0000-0000-000000008812','Academy supervisor',true,'00000000-0000-0000-0000-000000009812'),
  ('00000000-0000-0000-0000-000000008813','Academy other supervisor',true,'00000000-0000-0000-0000-000000009813'),
  ('00000000-0000-0000-0000-000000008814','Academy C-Level member',true,'00000000-0000-0000-0000-000000009814'),
  ('00000000-0000-0000-0000-000000008815','Academy C-Level outsider',true,'00000000-0000-0000-0000-000000009815'),
  ('00000000-0000-0000-0000-000000008816','Academy client owner',true,'00000000-0000-0000-0000-000000009816'),
  ('00000000-0000-0000-0000-000000008817','Academy inactive profile',false,'00000000-0000-0000-0000-000000009817'),
  ('00000000-0000-0000-0000-000000008818','Academy inactive membership',true,'00000000-0000-0000-0000-000000009818')
on conflict(id) do update set
  name=excluded.name,
  active=excluded.active,
  central_user_id=excluded.central_user_id;
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008811','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008812','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008813','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008814','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008816','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008817','operator',true),
  ('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008818','operator',false);
insert into public.user_roles(user_id,role) values
  ('00000000-0000-0000-0000-000000008811','seller'),
  ('00000000-0000-0000-0000-000000008814','c_level'),
  ('00000000-0000-0000-0000-000000008815','c_level'),
  ('00000000-0000-0000-0000-000000008816','client')
on conflict(user_id,role) do nothing;
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
  ('00000000-0000-0000-0000-000000008821','00000000-0000-0000-0000-000000008801','Academy Team One','00000000-0000-0000-0000-000000008812',true),
  ('00000000-0000-0000-0000-000000008822','00000000-0000-0000-0000-000000008801','Academy Team Two','00000000-0000-0000-0000-000000008813',true);
insert into public.commercial_team_members(team_id,seller_user_id,active) values
  ('00000000-0000-0000-0000-000000008821','00000000-0000-0000-0000-000000008811',true),
  ('00000000-0000-0000-0000-000000008821','00000000-0000-0000-0000-000000008817',true),
  ('00000000-0000-0000-0000-000000008821','00000000-0000-0000-0000-000000008818',true);
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason)
values('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000009811','academy.learn','grant','pgTAP Academy learner');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled,config)
values('00000000-0000-0000-0000-000000008801','eva.academy',true,'{}'::jsonb);
insert into private.eva_academy_modules(id,empresa_id,legacy_source_id,slug,title,published,content,source_payload) values
  ('00000000-0000-0000-0000-000000008841','00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008841','atendimento-seguro','Atendimento seguro',true,'{"blocks":[{"type":"text","value":"Conteúdo aprovado"}]}'::jsonb,'{"legacy_only":"never expose"}'::jsonb);
insert into private.eva_academy_lessons(id,empresa_id,module_id,legacy_source_id,title,published,content,source_payload) values
  ('00000000-0000-0000-0000-000000008842','00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008841','00000000-0000-0000-0000-000000008842','Passo 1',true,'{"blocks":[{"type":"text","value":"Leia antes de avançar"}]}'::jsonb,'{"legacy_only":"never expose"}'::jsonb);
select set_config('request.jwt.claim.sub','',true);
select throws_ok($$select public.eva_academy_my_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy learner scope denied','unauthenticated caller is denied');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000009811',true);
select is((public.eva_academy_my_progress('00000000-0000-0000-0000-000000008801')->'learner'->>'userId')::uuid,'00000000-0000-0000-0000-000000008811'::uuid,'central auth subject resolves to the distinct operational profile');
select ok(not (public.eva_academy_module('00000000-0000-0000-0000-000000008801','atendimento-seguro')->'module' ? 'sourcePayload'),'module RPC never returns raw source payload');
select is((public.eva_academy_complete_lesson('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008842')->'totals'->>'lessonsCompleted')::int,1,'seller completes own published lesson');
select lives_ok($$select public.eva_academy_complete_lesson('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000008842')$$,'replaying completion is idempotent');
select is((select count(*) from private.eva_academy_lesson_progress where empresa_id='00000000-0000-0000-0000-000000008801' and profile_user_id='00000000-0000-0000-0000-000000008811' and lesson_id='00000000-0000-0000-0000-000000008842'),1::bigint,'idempotent completion keeps one own progress record');
select throws_ok($$select public.eva_academy_my_progress('00000000-0000-0000-0000-000000008802')$$,'42501','Academy learner scope denied','member cannot read another company');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000009812',true);
select throws_ok($$select public.eva_academy_team_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy team scope denied','supervisor without academy.team.read is denied');
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason)
values('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000009812','academy.team.read','grant','pgTAP Academy supervisor');
select is((public.eva_academy_team_progress('00000000-0000-0000-0000-000000008801')->'teams'->0->>'teamId')::uuid,'00000000-0000-0000-0000-000000008821'::uuid,'supervisor receives only assigned team');
select is(jsonb_array_length(public.eva_academy_team_progress('00000000-0000-0000-0000-000000008801')->'teams'->0->'learners'),1,'rollup excludes inactive profile and inactive company membership');
update private.eva_feature_flag_overrides set enabled=false where empresa_id='00000000-0000-0000-0000-000000008801' and flag_key='eva.academy';
select throws_ok($$select public.eva_academy_team_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy team scope denied','supervisor with capability is denied while Academy flag is OFF');
update private.eva_feature_flag_overrides set enabled=true where empresa_id='00000000-0000-0000-0000-000000008801' and flag_key='eva.academy';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000009814',true);
select throws_ok($$select public.eva_academy_company_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy company scope denied','C-Level without academy.company.read is denied');
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason)
values('00000000-0000-0000-0000-000000008801','00000000-0000-0000-0000-000000009814','academy.company.read','grant','pgTAP Academy C-Level');
select lives_ok($$select public.eva_academy_company_progress('00000000-0000-0000-0000-000000008801')$$,'C-Level with selected-company membership can view company');
update private.eva_feature_flag_overrides set enabled=false where empresa_id='00000000-0000-0000-0000-000000008801' and flag_key='eva.academy';
select throws_ok($$select public.eva_academy_company_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy company scope denied','C-Level with capability is denied while Academy flag is OFF');
update private.eva_feature_flag_overrides set enabled=true where empresa_id='00000000-0000-0000-0000-000000008801' and flag_key='eva.academy';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000009815',true);
select throws_ok($$select public.eva_academy_company_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy company scope denied','C-Level without selected-company membership is denied');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000009816',true);
select throws_ok($$select public.eva_academy_my_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy learner scope denied','client member cannot call seller Academy RPC');
select throws_ok($$select public.eva_academy_company_progress('00000000-0000-0000-0000-000000008801')$$,'42501','Academy company scope denied','client owner never becomes company C-Level');

insert into private.eva_academy_import_batches(id,empresa_id,source_name,foundation_version,foundation_fingerprint,source_snapshot_sha256,immutable_backup_ref,immutable_backup_sha256,expected_counts,expected_checksums)
values ('00000000-0000-0000-0000-000000008831','00000000-0000-0000-0000-000000008801','legacy_yatta_academy','2.0.0','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',repeat('a',64),'worm://academy/fixture',repeat('b',64),
  (select jsonb_object_agg(entity,case when entity='profiles' then 1 else 0 end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)),
  (select jsonb_object_agg(entity,case when entity='profiles' then encode(extensions.digest(repeat('c',64),'sha256'),'hex') else 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)));
insert into private.eva_academy_import_stage_rows(batch_id,source_entity,legacy_row_id,payload,canonical_hash)
values ('00000000-0000-0000-0000-000000008831','profiles','00000000-0000-0000-0000-000000008832','{}',repeat('c',64));
select is((private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008831')->>'verified')::boolean,false,'batch with missing central_user_id is rejected');

insert into private.eva_academy_import_batches(id,empresa_id,source_name,foundation_version,foundation_fingerprint,source_snapshot_sha256,immutable_backup_ref,immutable_backup_sha256,expected_counts,expected_checksums)
values ('00000000-0000-0000-0000-000000008833','00000000-0000-0000-0000-000000008801','legacy_yatta_academy','2.0.0','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',repeat('d',64),'worm://academy/fixture-duplicate',repeat('e',64),
  (select jsonb_object_agg(entity,case when entity='profiles' then 2 else 0 end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)),
  (select jsonb_object_agg(entity,case when entity='profiles' then encode(extensions.digest(repeat('f',64)||E'\n'||repeat('0',64),'sha256'),'hex') else 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)));
insert into private.eva_academy_import_stage_rows(batch_id,source_entity,legacy_row_id,subject_central_user_id,payload,canonical_hash) values
  ('00000000-0000-0000-0000-000000008833','profiles','00000000-0000-0000-0000-000000008834','00000000-0000-0000-0000-000000008811','{}',repeat('f',64)),
  ('00000000-0000-0000-0000-000000008833','profiles','00000000-0000-0000-0000-000000008835','00000000-0000-0000-0000-000000008811','{}',repeat('0',64));
select is((private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008833')->>'verified')::boolean,false,'batch with duplicate central_user_id is rejected');
select is(
  jsonb_array_length(private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008833')->'mismatches'),
  0,
  'two-row checksum is SHA-256 of canonical hashes ordered by legacy_row_id with one LF and no trailing delimiter');

-- All 34 authoritative entities are represented; 32 are deliberately empty
-- here and must hash to SHA-256(empty), while two carry private evidence.
insert into private.eva_academy_import_batches(id,empresa_id,source_name,foundation_version,foundation_fingerprint,source_snapshot_sha256,immutable_backup_ref,immutable_backup_sha256,expected_counts,expected_checksums)
values ('00000000-0000-0000-0000-000000008836','00000000-0000-0000-0000-000000008801','legacy_yatta_academy','2.0.0','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',repeat('5',64),'worm://academy/fixture-complete',repeat('6',64),
  (select jsonb_object_agg(entity,case when entity in ('seller_training_plans','game_practice_attempts') then 1 else 0 end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)),
  (select jsonb_object_agg(entity,case
    when entity='seller_training_plans' then encode(extensions.digest(repeat('1',64),'sha256'),'hex')
    when entity='game_practice_attempts' then encode(extensions.digest(repeat('2',64),'sha256'),'hex')
    else 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' end)
   from unnest(private.eva_academy_foundation_source_entities()) entities(entity)));
insert into private.eva_academy_import_stage_rows(batch_id,source_entity,legacy_row_id,subject_central_user_id,payload,canonical_hash) values
  ('00000000-0000-0000-0000-000000008836','seller_training_plans','00000000-0000-0000-0000-000000008837','00000000-0000-0000-0000-000000009811','{"raw_marker":"private training plan evidence"}',repeat('1',64)),
  ('00000000-0000-0000-0000-000000008836','game_practice_attempts','00000000-0000-0000-0000-000000008838','00000000-0000-0000-0000-000000009811','{"raw_marker":"private practice attempt evidence"}',repeat('2',64));
select is((select count(distinct source_entity) from private.eva_academy_import_stage_rows where batch_id='00000000-0000-0000-0000-000000008836'),2::bigint,'both omitted historical entities are preserved');
select is((select count(*) from private.eva_academy_import_stage_rows staged join private.eva_academy_import_batches batch on batch.id=staged.batch_id where staged.batch_id='00000000-0000-0000-0000-000000008836' and batch.empresa_id='00000000-0000-0000-0000-000000008801'),2::bigint,'both historical entities remain scoped to their import company');
select is((private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008836')->>'verified')::boolean,true,'exact 34/34 parity verifies empty and non-empty historical entities');
select throws_ok($$update private.eva_academy_import_stage_rows set payload='{}' where batch_id='00000000-0000-0000-0000-000000008836' and source_entity='seller_training_plans'$$,'55000','Academy import evidence is append-only','training-plan evidence rejects update');
select throws_ok($$delete from private.eva_academy_import_stage_rows where batch_id='00000000-0000-0000-0000-000000008836' and source_entity='game_practice_attempts'$$,'55000','Academy import evidence is append-only','practice-attempt evidence rejects delete');

insert into private.eva_academy_import_batches(id,empresa_id,source_name,foundation_version,foundation_fingerprint,source_snapshot_sha256,immutable_backup_ref,immutable_backup_sha256,expected_counts,expected_checksums)
values ('00000000-0000-0000-0000-000000008839','00000000-0000-0000-0000-000000008801','legacy_yatta_academy','2.0.0','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',repeat('7',64),'worm://academy/fixture-incomplete',repeat('8',64),
  ((select jsonb_object_agg(entity,case when entity='seller_training_plans' then 1 else 0 end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)) - 'game_practice_attempts') || '{"unexpected_entity":0}'::jsonb,
  ((select jsonb_object_agg(entity,case when entity='seller_training_plans' then encode(extensions.digest(repeat('1',64),'sha256'),'hex') else 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)) - 'game_practice_attempts') || jsonb_build_object('unexpected_entity','e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'));
insert into private.eva_academy_import_stage_rows(batch_id,source_entity,legacy_row_id,subject_central_user_id,payload,canonical_hash)
values ('00000000-0000-0000-0000-000000008839','seller_training_plans','00000000-0000-0000-0000-000000008840','00000000-0000-0000-0000-000000009811','{}',repeat('1',64));
select is((private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008839')->>'verified')::boolean,false,'missing authoritative and unexpected manifest entities reject parity');
select ok(
  (private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008839')->'mismatches') @> '[{"entity":"game_practice_attempts"}]'::jsonb
  and (private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008839')->'mismatches') @> '[{"entity":"unexpected_entity"}]'::jsonb,
  'parity reports both the missing mandatory entity and unexpected entity');

insert into private.eva_academy_import_batches(id,empresa_id,source_name,foundation_version,foundation_fingerprint,source_snapshot_sha256,immutable_backup_ref,immutable_backup_sha256,expected_counts,expected_checksums)
values ('00000000-0000-0000-0000-000000008844','00000000-0000-0000-0000-000000008801','legacy_yatta_academy','2.0.0','c8000c348a932342fa7fd43a8220f0d2ef51b77d891d0b1a4be955cd759827c2',repeat('9',64),'worm://academy/fixture-checksum',repeat('a',64),
  (select jsonb_object_agg(entity,0) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)),
  (select jsonb_object_agg(entity,case when entity='academy_settings' then repeat('f',64) else 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' end) from unnest(private.eva_academy_foundation_source_entities()) entities(entity)));
select is((private.eva_academy_verify_import_batch('00000000-0000-0000-0000-000000008844')->>'verified')::boolean,false,'checksum drift rejects an otherwise exact empty 34-entity manifest');

insert into private.eva_academy_identity_link_ledger(batch_id,legacy_central_user_id,profile_user_id,match_method)
values ('00000000-0000-0000-0000-000000008831','00000000-0000-0000-0000-000000008811','00000000-0000-0000-0000-000000008811','exact_central_user_id');
select throws_ok($$update private.eva_academy_identity_link_ledger set match_method='exact_central_user_id' where batch_id='00000000-0000-0000-0000-000000008831'$$,'55000','Academy import evidence is append-only','identity ledger rejects update');
select throws_ok($$delete from private.eva_academy_identity_link_ledger where batch_id='00000000-0000-0000-0000-000000008831'$$,'55000','Academy import evidence is append-only','identity ledger rejects delete');

select * from finish();
rollback;
