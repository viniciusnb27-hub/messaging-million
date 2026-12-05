begin;
create extension if not exists pgtap with schema extensions;
select plan(87);

-- Synthetic identities exercise the canonical role and assignment graph. The
-- C-Level fixture is a company member but is deliberately not the singleton owner.
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('e1412000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-clevel@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1412000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-franchise@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1412000-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-supervisor@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1412000-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-seller-a@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1412000-0000-4000-8000-000000000005','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-seller-b@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1412000-0000-4000-8000-000000000006','00000000-0000-0000-0000-000000000000','authenticated','authenticated','academy-clevel-reviewer@example.test','not-used',now(),'{}','{}',now(),now())
on conflict(id) do nothing;
insert into public.profiles(id,name,email,active) values
 ('e1412000-0000-4000-8000-000000000001','Academy C-Level','academy-clevel@example.test',true),
 ('e1412000-0000-4000-8000-000000000002','Academy Franchise','academy-franchise@example.test',true),
 ('e1412000-0000-4000-8000-000000000003','Academy Supervisor','academy-supervisor@example.test',true),
 ('e1412000-0000-4000-8000-000000000004','Academy Seller A','academy-seller-a@example.test',true),
 ('e1412000-0000-4000-8000-000000000005','Academy Seller B','academy-seller-b@example.test',true),
 ('e1412000-0000-4000-8000-000000000006','Academy C-Level Reviewer','academy-clevel-reviewer@example.test',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active)
values('e1412000-0000-4000-8000-000000000010','Academy Scope Synthetic','academy-scope-synthetic',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000001','operator','{}',true),
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002','operator','{}',true),
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003','operator','{}',true),
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000004','seller','{}',true),
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000005','seller','{}',true),
 ('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000006','operator','{}',true)
on conflict(empresa_id,user_id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('e1412000-0000-4000-8000-000000000001','c_level'),
 ('e1412000-0000-4000-8000-000000000002','franchise_manager'),
 ('e1412000-0000-4000-8000-000000000003','supervisor'),
 ('e1412000-0000-4000-8000-000000000004','seller'),
 ('e1412000-0000-4000-8000-000000000005','seller'),
 ('e1412000-0000-4000-8000-000000000006','c_level')
on conflict do nothing;
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
 ('e1412000-0000-4000-8000-000000000011','e1412000-0000-4000-8000-000000000010','Academy Scope Team A','e1412000-0000-4000-8000-000000000003',true),
 ('e1412000-0000-4000-8000-000000000012','e1412000-0000-4000-8000-000000000010','Academy Scope Team B','e1412000-0000-4000-8000-000000000005',true)
on conflict(id) do update set active=true;
insert into public.commercial_team_members(team_id,seller_user_id,active) values
 ('e1412000-0000-4000-8000-000000000011','e1412000-0000-4000-8000-000000000004',true),
 ('e1412000-0000-4000-8000-000000000012','e1412000-0000-4000-8000-000000000005',true)
on conflict(team_id,seller_user_id) do update set active=true;
insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,
  external_share_bps,franchise_owner_user_id,source_commercial_team_id,active) values
 ('e1412000-0000-4000-8000-000000000101','e1412000-0000-4000-8000-000000000010','academy-unit-a','Academy Unit A','franchise_external','management_only',0,3000,'e1412000-0000-4000-8000-000000000002','e1412000-0000-4000-8000-000000000011',true),
 ('e1412000-0000-4000-8000-000000000102','e1412000-0000-4000-8000-000000000010','academy-unit-b','Academy Unit B','franchise_external','management_only',0,3000,null,'e1412000-0000-4000-8000-000000000012',true)
on conflict(id) do update set franchise_owner_user_id=excluded.franchise_owner_user_id,
  source_commercial_team_id=excluded.source_commercial_team_id,active=true;

select has_function('private','eva_academy_can_read_progress',array['uuid','uuid','uuid','uuid','uuid','uuid'],'Academy progress scope helper requires product scope');
select has_function('private','eva_academy_can_access_course_scope',array['uuid','uuid','uuid','uuid'],'Academy course visibility is restricted to product and assigned scopes');
select has_function('private','eva_academy_unit_scope_is_unambiguous',array['uuid','uuid'],'Academy rejects ambiguous franchise team mapping');
select has_function('public','eva_academy_snapshot',array['uuid'],'Academy snapshot remains the only learner content projection');
select has_function('public','eva_academy_course_propose',array['uuid','uuid','text','text','text','uuid','uuid','integer','text','text'],'typed course authoring RPC requires tenant and idempotency key');
select has_function('public','eva_academy_lesson_propose',array['uuid','uuid','text','text','text','jsonb','integer','boolean','text'],'typed lesson authoring RPC requires an idempotency key');
select has_function('public','eva_academy_module_propose',array['uuid','uuid','text','text','text','integer','text'],'typed module authoring RPC requires an idempotency key');
select has_function('public','eva_academy_content_review',array['uuid','text','text','text'],'human-reviewed publication RPC requires an idempotency key');
select has_function('public','eva_academy_issue_certification',array['uuid','text'],'certification RPC requires an idempotency key');
select has_function('private','eva_academy_record_command',array['uuid','text','text','uuid','text','jsonb','text','uuid'],'Academy mutations use the custom command handler');
select has_function('private','eva_academy_lock_idempotency',array['uuid','text','text'],'Academy mutations serialize idempotency keys');
select has_function('private','eva_academy_command_replay',array['uuid','text','text','text'],'Academy mutations replay a matching request');
select has_function('private','eva_academy_is_c_level',array['uuid','uuid'],'Academy authoring follows the company C-Level role');

select ok((select relrowsecurity from pg_class where oid='private.eva_academy_content_revisions'::regclass),'content revision history has RLS');
select ok(not has_table_privilege('authenticated','private.eva_academy_content_revisions','select'),'clients cannot read private content revision ledger');
select ok(coalesce((select pg_get_expr(polqual,polrelid)='false' from pg_policy where polrelid='public.eva_academy_lessons'::regclass and polname='eva_academy_lessons_read'),false),'direct lesson reads are denied by RLS');
select ok(not has_table_privilege('authenticated','public.eva_academy_courses','update'),'course publication bypass is revoked');
select ok((select prosecdef from pg_proc where oid='public.eva_academy_snapshot(uuid)'::regprocedure),'snapshot is server-side scoped');
select ok(position('to_jsonb(lesson)' in pg_get_functiondef('public.eva_academy_snapshot(uuid)'::regprocedure))=0
  and position('lesson.content,' in pg_get_functiondef('public.eva_academy_snapshot(uuid)'::regprocedure))=0,
  'snapshot never serializes raw lesson JSON or answer key');
select ok(position('lesson.lesson_type=''CONTENT''' in pg_get_functiondef('public.eva_academy_snapshot(uuid)'::regprocedure))>0,'learner snapshot excludes quizzes and assessment answers');

select ok(not private.eva_is_c_level_owner('e1412000-0000-4000-8000-000000000001'),'synthetic C-Level is not the singleton owner');
select ok(private.eva_academy_is_c_level('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000001'),'active company member with the C-Level role passes Academy governance');
select ok(private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000001','academy.content.publish'),'C-Level role grants Academy publish capability without singleton ownership');
select ok(private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000001','academy.content.propose'),'C-Level role grants Academy proposal capability');
select ok(private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000001','academy.company.read'),'C-Level role grants company Academy progress view');
select ok(private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002','academy.franchise.read'),'assigned franchise manager receives Academy franchise-read capability');
select ok(private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002',null,'e1412000-0000-4000-8000-000000000101'),'franchise manager reads own unit course');
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002',null,'e1412000-0000-4000-8000-000000000102'),'franchise manager cannot read another unit course');
select ok(private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002','e1412000-0000-4000-8000-000000000004',null,null,'e1412000-0000-4000-8000-000000000101'),'franchise manager reads assigned seller grade');
select ok(not private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002','e1412000-0000-4000-8000-000000000005',null,null,'e1412000-0000-4000-8000-000000000101'),'franchise manager cannot read seller outside assigned team');
select ok(private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003',null,'e1412000-0000-4000-8000-000000000101'),'supervisor reads assigned team course');
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003',null,'e1412000-0000-4000-8000-000000000102'),'supervisor cannot read another team course');
select ok(private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003','e1412000-0000-4000-8000-000000000004',null,null,'e1412000-0000-4000-8000-000000000101'),'supervisor reads assigned seller grade');
select ok(not private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003','e1412000-0000-4000-8000-000000000005',null,null,'e1412000-0000-4000-8000-000000000102'),'supervisor cannot read seller grade from another team');
select ok(private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000004',null,'e1412000-0000-4000-8000-000000000101'),'seller reads assigned team course');
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000004',null,'e1412000-0000-4000-8000-000000000102'),'seller cannot read another team course');
select ok(not private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000004','e1412000-0000-4000-8000-000000000005',null,null,'e1412000-0000-4000-8000-000000000102'),'seller cannot read another learner grade');
select ok(not private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002','academy.content.publish'),'franchise manager cannot publish Academy content');
select ok(not private.eva_academy_has_capability('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003','academy.content.publish'),'supervisor cannot publish Academy content');
select ok(position('private.eva_academy_is_c_level' in pg_get_functiondef('public.eva_academy_content_review(uuid,text,text,text)'::regprocedure))>0,'publish RPC uses company C-Level role authorization');
select ok(position('v_revision.created_by=v_actor' in pg_get_functiondef('public.eva_academy_content_review(uuid,text,text,text)'::regprocedure))>0,'publish and reject both deny the revision author');
select ok((select requires_human_approval from public.eva_command_catalog where command_type='academy.content.review'),'content review command catalog requires independent human approval');

-- Real authenticated snapshots prove the server-side scope through the public RPC.
insert into public.eva_academy_courses(id,empresa_id,business_unit_id,course_key,title,status,created_by,updated_by)
values
 ('e1412000-0000-4000-8000-000000000201','e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000101','unit-a','Unit A course','PUBLISHED','e1412000-0000-4000-8000-000000000001','e1412000-0000-4000-8000-000000000001'),
 ('e1412000-0000-4000-8000-000000000202','e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000102','unit-b','Unit B course','PUBLISHED','e1412000-0000-4000-8000-000000000001','e1412000-0000-4000-8000-000000000001');
insert into public.eva_academy_modules(id,course_id,module_key,title,status) values
 ('e1412000-0000-4000-8000-000000000211','e1412000-0000-4000-8000-000000000201','a','A','PUBLISHED'),
 ('e1412000-0000-4000-8000-000000000212','e1412000-0000-4000-8000-000000000202','b','B','PUBLISHED');
insert into public.eva_academy_lessons(id,module_id,lesson_key,title,content,status) values
 ('e1412000-0000-4000-8000-000000000221','e1412000-0000-4000-8000-000000000211','a','A lesson','{"text":"A"}','PUBLISHED'),
 ('e1412000-0000-4000-8000-000000000222','e1412000-0000-4000-8000-000000000212','b','B lesson','{"text":"B"}','PUBLISHED');
insert into public.eva_academy_enrollments(id,empresa_id,course_id,user_id,status,progress_bps)
values
 ('e1412000-0000-4000-8000-000000000231','e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000201','e1412000-0000-4000-8000-000000000004','IN_PROGRESS',5000),
 ('e1412000-0000-4000-8000-000000000232','e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000202','e1412000-0000-4000-8000-000000000005','IN_PROGRESS',2500);
insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,score_bps,attempts)
values
 ('e1412000-0000-4000-8000-000000000231','e1412000-0000-4000-8000-000000000221','COMPLETED',8500,1),
 ('e1412000-0000-4000-8000-000000000232','e1412000-0000-4000-8000-000000000222','COMPLETED',6000,1);

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,'C-Level authenticated snapshot includes both assigned-unit courses');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),2,'C-Level authenticated snapshot includes company progress');
select is((public.eva_academy_course_propose('e1412000-0000-4000-8000-000000000010',null,'global-course','Global course',null,null,null,7000,null,'global-course-key')->>'courseId'),
          (public.eva_academy_course_propose('e1412000-0000-4000-8000-000000000010',null,'global-course','Global course',null,null,null,7000,null,'global-course-key')->>'courseId'),
          'same-key global course proposal replays the original response');
select throws_ok($$select public.eva_academy_course_propose('e1412000-0000-4000-8000-000000000010',null,'global-course','Different title',null,null,null,7000,null,'global-course-key')$$,
  '22023',null,'reusing a proposal key with changed input is rejected');
select set_config('test.academy_revision_id',
  public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'pendingContent'->0->>'id',true);
select throws_ok($$select public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'PUBLISH','C-Level global course test','maker-publish')$$,
  '42501',null,'revision author cannot approve their own publication');
select throws_ok($$select public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'REJECT','author rejection','maker-reject')$$,
  '42501',null,'revision author cannot reject their own publication');
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000006","role":"authenticated"}',true);
select is((public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'PUBLISH','C-Level global course test','publish-review-retry')->>'status'),
  'PUBLISHED','independent non-singleton C-Level can publish through the authenticated RPC');
select is((public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'PUBLISH','C-Level global course test','publish-review-retry')->>'revisionId'),
  current_setting('test.academy_revision_id'),'publish retry replays after the revision leaves DRAFT');
select throws_ok($$select public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'REJECT','different reason','publish-review-retry')$$,
  '22023',null,'review idempotency key rejects a different decision or reason');
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select public.eva_academy_course_propose('e1412000-0000-4000-8000-000000000010',null,'global-reject-course','Global reject course',null,null,null,7000,null,'global-reject-proposal');
select set_config('test.academy_revision_id',
  public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'pendingContent'->0->>'id',true);
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000006","role":"authenticated"}',true);
select is((public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'REJECT','Independent rejection','reject-review-retry')->>'status'),
  'REJECTED','independent reviewer can reject a revision');
select is((public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'REJECT','Independent rejection','reject-review-retry')->>'revisionId'),
  current_setting('test.academy_revision_id'),'reject retry replays after the revision leaves DRAFT');
select throws_ok($$select public.eva_academy_content_review(current_setting('test.academy_revision_id')::uuid,'PUBLISH','changed decision','reject-review-retry')$$,
  '22023',null,'reject idempotency key rejects a changed decision');
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,'franchise snapshot includes its assigned unit course and the company-wide course');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),1,'franchise snapshot includes only assigned seller progress');
select is((public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'progress'->0->>'score_bps'),'8500','franchise snapshot exposes assigned grade');
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000003","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,'supervisor snapshot includes the assigned team course and the company-wide course');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),1,'supervisor snapshot includes only assigned team progress');
select is((public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'progress'->0->>'score_bps'),'8500','supervisor snapshot exposes assigned grade');
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000004","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,'seller snapshot includes the assigned team course and the company-wide course');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),1,'seller snapshot includes only personal progress');
select is((select count(*)::integer from public.eva_academy_enrollments),'1','direct enrollment RLS shows only the authenticated seller enrollment');
select is((public.eva_academy_enroll('e1412000-0000-4000-8000-000000000201','e1412000-0000-4000-8000-000000000004','enroll-retry')->'enrollment'->>'id'),
          (public.eva_academy_enroll('e1412000-0000-4000-8000-000000000201','e1412000-0000-4000-8000-000000000004','enroll-retry')->'enrollment'->>'id'),
          'same-key enrollment retry returns the original enrollment');
select is((public.eva_academy_complete_lesson('e1412000-0000-4000-8000-000000000231','e1412000-0000-4000-8000-000000000221',null,'{}','lesson-retry')->'progress'->>'attempts'),
          (public.eva_academy_complete_lesson('e1412000-0000-4000-8000-000000000231','e1412000-0000-4000-8000-000000000221',null,'{}','lesson-retry')->'progress'->>'attempts'),
          'same-key lesson completion retry replays without adding another attempt');
select is((public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'progress'->0->>'attempts'),'2',
          'idempotent lesson completion records exactly one new attempt');
reset role;

update public.eva_academy_enrollments set status='PASSED',best_score_bps=8500
where id='e1412000-0000-4000-8000-000000000231';
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000004","role":"authenticated"}',true);
select is((public.eva_academy_issue_certification('e1412000-0000-4000-8000-000000000231','cert-retry')->'certification'->>'id'),
          (public.eva_academy_issue_certification('e1412000-0000-4000-8000-000000000231','cert-retry')->'certification'->>'id'),
          'same-key certificate retry returns the original certificate without reissuing');
select is((select count(*)::integer from public.eva_academy_certifications where course_id='e1412000-0000-4000-8000-000000000201'
  and user_id='e1412000-0000-4000-8000-000000000004'),1,'same-key certificate retry keeps exactly one certificate row');
reset role;

select is((select count(*)::integer from public.eva_commands where empresa_id='e1412000-0000-4000-8000-000000000010'
  and command_type in ('academy.course.propose','academy.content.review','academy.enroll','academy.lesson.complete','academy.certify')
  and idempotency_key in ('global-course-key','publish-review-retry','global-reject-proposal','reject-review-retry','enroll-retry','lesson-retry','cert-retry')),7,
  'course, review, enrollment, completion, and certification mutations each produce one command');
select is((select count(*)::integer from public.eva_commands where empresa_id='e1412000-0000-4000-8000-000000000010'
  and command_type='academy.content.review' and idempotency_key='publish-review-retry'
  and actor_user_id='e1412000-0000-4000-8000-000000000001' and approved_by='e1412000-0000-4000-8000-000000000006'
  and approved_at is not null),1,'review audit binds approval to the independent human reviewer');
select is((select count(*)::integer from public.eva_event_ledger where causation_id in
  (select id from public.eva_commands where empresa_id='e1412000-0000-4000-8000-000000000010'
    and idempotency_key in ('global-course-key','publish-review-retry','global-reject-proposal','reject-review-retry','enroll-retry','lesson-retry','cert-retry'))),7,
  'each idempotent mutation emits one causally linked ledger event');

select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000099','e1412000-0000-4000-8000-000000000001',null,null),
  'company-global courses remain inaccessible outside their tenant context');

-- Product-scoped Academy access requires an active product entitlement with open permission.
select set_config('test.academy_product_id',
  (select id::text from public.eva_products where code='MOBIMEDICAL' and status='active'),true);
insert into public.eva_academy_courses(id,empresa_id,product_id,business_unit_id,course_key,title,status,created_by,updated_by)
values('e1412000-0000-4000-8000-000000000203','e1412000-0000-4000-8000-000000000010',
  current_setting('test.academy_product_id')::uuid,'e1412000-0000-4000-8000-000000000101',
  'product-scoped','Product scoped course','PUBLISHED','e1412000-0000-4000-8000-000000000001','e1412000-0000-4000-8000-000000000001');
insert into public.eva_academy_modules(id,course_id,module_key,title,status)
values('e1412000-0000-4000-8000-000000000213','e1412000-0000-4000-8000-000000000203','product','Product','PUBLISHED');
insert into public.eva_academy_lessons(id,module_id,lesson_key,title,content,status)
values('e1412000-0000-4000-8000-000000000223','e1412000-0000-4000-8000-000000000213','product','Product lesson','{"text":"Scoped"}','PUBLISHED');
insert into public.eva_academy_enrollments(id,empresa_id,course_id,user_id,status,progress_bps)
values('e1412000-0000-4000-8000-000000000233','e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000203',
  'e1412000-0000-4000-8000-000000000004','IN_PROGRESS',5000);
insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,score_bps,attempts)
values('e1412000-0000-4000-8000-000000000233','e1412000-0000-4000-8000-000000000223','COMPLETED',9200,1);

select ok(private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010',
  'e1412000-0000-4000-8000-000000000001',current_setting('test.academy_product_id')::uuid,'e1412000-0000-4000-8000-000000000101'),
  'C-Level content publisher can manage Academy product scope without learner entitlement');
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010',
  'e1412000-0000-4000-8000-000000000002',current_setting('test.academy_product_id')::uuid,'e1412000-0000-4000-8000-000000000101'),
  'franchise cannot open product-scoped Academy course without product entitlement');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,
  'franchise snapshot excludes product-scoped course without entitlement');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),1,
  'franchise snapshot excludes product-scoped team grades without entitlement');
reset role;
insert into public.eva_user_product_access(user_id,empresa_id,product_id,access_status,can_open)
values('e1412000-0000-4000-8000-000000000002','e1412000-0000-4000-8000-000000000010',
  current_setting('test.academy_product_id')::uuid,'enabled',true)
on conflict(user_id,empresa_id,product_id) do update set access_status='enabled',can_open=true,valid_from=now(),valid_until=null;
select ok(private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010',
  'e1412000-0000-4000-8000-000000000002',current_setting('test.academy_product_id')::uuid,'e1412000-0000-4000-8000-000000000101'),
  'franchise opens only the product-scoped course for an entitled product');
select ok(private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010',
  'e1412000-0000-4000-8000-000000000002','e1412000-0000-4000-8000-000000000004',
  'e1412000-0000-4000-8000-000000000203',current_setting('test.academy_product_id')::uuid,
  'e1412000-0000-4000-8000-000000000101'),
  'franchise reads an assigned seller grade only after product entitlement');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),3,
  'entitled franchise snapshot includes its unit course and product-scoped course');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),2,
  'entitled franchise snapshot includes assigned product-scoped team grade');
select ok((public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'progress') @> '[{"score_bps":9200}]'::jsonb,
  'entitled franchise snapshot includes assigned product-scoped assessment score');
reset role;
update public.eva_user_product_access set access_status='suspended'
where user_id='e1412000-0000-4000-8000-000000000002'
  and empresa_id='e1412000-0000-4000-8000-000000000010'
  and product_id=current_setting('test.academy_product_id')::uuid;
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010',
  'e1412000-0000-4000-8000-000000000002',current_setting('test.academy_product_id')::uuid,'e1412000-0000-4000-8000-000000000101'),
  'suspended product entitlement immediately revokes franchise Academy access');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'courses'),2,
  'suspended product entitlement hides its Academy course');
select is(jsonb_array_length(public.eva_academy_snapshot('e1412000-0000-4000-8000-000000000010')->'enrollments'),1,
  'suspended product entitlement hides its Academy grade');
reset role;

insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,
  external_share_bps,source_commercial_team_id,active)
values('e1412000-0000-4000-8000-000000000103','e1412000-0000-4000-8000-000000000010',
  'academy-unit-a-duplicate','Academy Duplicate Mapping','franchise_like','management_only',0,3000,
  'e1412000-0000-4000-8000-000000000011',true);
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000002',null,'e1412000-0000-4000-8000-000000000101'),'franchise course scope fails closed on duplicate team mapping');
select ok(not private.eva_academy_can_access_course_scope('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003',null,'e1412000-0000-4000-8000-000000000101'),'supervisor course scope fails closed on duplicate team mapping');
select ok(not private.eva_academy_can_read_progress('e1412000-0000-4000-8000-000000000010','e1412000-0000-4000-8000-000000000003','e1412000-0000-4000-8000-000000000004',null,null,'e1412000-0000-4000-8000-000000000101'),'supervisor progress scope fails closed on duplicate team mapping');


select * from finish();
rollback;
