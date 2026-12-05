begin;
create extension if not exists pgtap with schema extensions;
select plan(20);

-- Empresa A (com o curso geral) e empresa B (usuário de fora). Ids sintéticos e1412100.
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('e1412100-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-seller@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412100-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-supervisor@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412100-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-franchise@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412100-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-client@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412100-0000-4000-8000-000000000005','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-outsider@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412100-0000-4000-8000-000000000006','00000000-0000-0000-0000-000000000000','authenticated','authenticated','acad-all-clevel@example.test','x',now(),'{}','{}',now(),now())
on conflict(id) do nothing;
insert into public.profiles(id,name,email,active) values
 ('e1412100-0000-4000-8000-000000000001','Seller','acad-all-seller@example.test',true),
 ('e1412100-0000-4000-8000-000000000002','Supervisor','acad-all-supervisor@example.test',true),
 ('e1412100-0000-4000-8000-000000000003','Franchise','acad-all-franchise@example.test',true),
 ('e1412100-0000-4000-8000-000000000004','Client','acad-all-client@example.test',true),
 ('e1412100-0000-4000-8000-000000000005','Outsider','acad-all-outsider@example.test',true),
 ('e1412100-0000-4000-8000-000000000006','CLevel','acad-all-clevel@example.test',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('e1412100-0000-4000-8000-000000000010','Academy Geral A','academy-geral-a',true),
 ('e1412100-0000-4000-8000-000000000020','Academy Geral B','academy-geral-b',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001','seller','{}',true),
 ('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000002','operator','{}',true),
 ('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000003','operator','{}',true),
 ('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000004','operator','{}',true),
 ('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000006','operator','{}',true),
 ('e1412100-0000-4000-8000-000000000020','e1412100-0000-4000-8000-000000000005','seller','{}',true)
on conflict(empresa_id,user_id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('e1412100-0000-4000-8000-000000000001','seller'),
 ('e1412100-0000-4000-8000-000000000002','supervisor'),
 ('e1412100-0000-4000-8000-000000000003','franchise_manager'),
 ('e1412100-0000-4000-8000-000000000004','client'),
 ('e1412100-0000-4000-8000-000000000005','seller'),
 ('e1412100-0000-4000-8000-000000000006','c_level')
on conflict do nothing;
-- Unidade da empresa A cuja equipe não tem o vendedor, o supervisor nem o franquia do teste.
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
 ('e1412100-0000-4000-8000-000000000011','e1412100-0000-4000-8000-000000000010','Equipe alheia','e1412100-0000-4000-8000-000000000006',true)
on conflict(id) do update set active=true;
insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,
  external_share_bps,franchise_owner_user_id,source_commercial_team_id,active) values
 ('e1412100-0000-4000-8000-000000000101','e1412100-0000-4000-8000-000000000010','academy-geral-unit','Unidade alheia','franchise_external','management_only',0,3000,null,'e1412100-0000-4000-8000-000000000011',true)
on conflict(id) do update set source_commercial_team_id=excluded.source_commercial_team_id,active=true;
insert into public.eva_academy_courses(id,empresa_id,business_unit_id,course_key,title,status,created_by,updated_by) values
 ('e1412100-0000-4000-8000-000000000201','e1412100-0000-4000-8000-000000000010',null,'geral-a','Curso geral A','PUBLISHED','e1412100-0000-4000-8000-000000000006','e1412100-0000-4000-8000-000000000006'),
 ('e1412100-0000-4000-8000-000000000202','e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000101','unit-a','Curso da unidade alheia','PUBLISHED','e1412100-0000-4000-8000-000000000006','e1412100-0000-4000-8000-000000000006');

select has_function('private','eva_academy_can_access_course_scope',array['uuid','uuid','uuid','uuid'],'escopo do curso existe');
select ok(private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001',null,null),'vendedor vê curso sem unidade e sem produto da própria empresa');
select ok(private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000002',null,null),'supervisor vê curso geral da própria empresa');
select ok(private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000003',null,null),'franchise_manager vê curso geral da própria empresa');
select ok(not private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000004',null,null),'quem não tem academy.learn não vê o curso geral');
select ok(not private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000005',null,null),'usuário de outra empresa não vê o curso geral da empresa A');
select ok(not private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000020','e1412100-0000-4000-8000-000000000001',null,null),'vendedor da empresa A não vê curso geral de outra empresa');
select ok(private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000020','e1412100-0000-4000-8000-000000000005',null,null),'vendedor da empresa B vê o curso geral da própria empresa');
select ok(not private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001',null,'e1412100-0000-4000-8000-000000000101'),'curso com unidade segue restrito à equipe da unidade');
select ok(not has_function_privilege('authenticated','private.eva_academy_can_access_course_scope(uuid,uuid,uuid,uuid)','execute'),'authenticated não executa a função privada');
select ok(coalesce((select proconfig::text like '%search_path=pg_catalog, public, private%' from pg_proc where oid='private.eva_academy_can_access_course_scope(uuid,uuid,uuid,uuid)'::regprocedure),false),'search_path fixo mantido');

-- Curso com produto e sem unidade segue só para a Diretoria (produto sem acesso do vendedor).
select ok(not private.eva_academy_can_access_course_scope('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001','e1412100-0000-4000-8000-0000000003ff',null),'curso com produto e sem unidade não vale para quem só tem academy.learn');
-- A regra nova não abre o progresso de outros alunos.
select ok(private.eva_academy_can_read_progress('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001','e1412100-0000-4000-8000-000000000001',null,null,null),'vendedor lê o próprio progresso no curso geral');
select ok(not private.eva_academy_can_read_progress('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000001','e1412100-0000-4000-8000-000000000002',null,null,null),'vendedor não lê o progresso de outro aluno no curso geral');
select ok(not private.eva_academy_can_read_progress('e1412100-0000-4000-8000-000000000010','e1412100-0000-4000-8000-000000000002','e1412100-0000-4000-8000-000000000001',null,null,null),'supervisor sem equipe não lê o progresso de um vendedor fora dela');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1412100-0000-4000-8000-000000000001","role":"authenticated"}',true);
select is((select array_agg(c->>'title') from jsonb_array_elements(public.eva_academy_snapshot('e1412100-0000-4000-8000-000000000010')->'courses') c),array['Curso geral A'],'snapshot do vendedor traz só o curso geral');
select set_config('request.jwt.claims','{"sub":"e1412100-0000-4000-8000-000000000002","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412100-0000-4000-8000-000000000010')->'courses'),1,'snapshot do supervisor traz o curso geral sem o da unidade alheia');
select set_config('request.jwt.claims','{"sub":"e1412100-0000-4000-8000-000000000003","role":"authenticated"}',true);
select is(jsonb_array_length(public.eva_academy_snapshot('e1412100-0000-4000-8000-000000000010')->'courses'),1,'snapshot do franchise_manager traz o curso geral sem o da unidade alheia');
select set_config('request.jwt.claims','{"sub":"e1412100-0000-4000-8000-000000000005","role":"authenticated"}',true);
select throws_ok($$select public.eva_academy_snapshot('e1412100-0000-4000-8000-000000000010')$$,'42501',null,'usuário da empresa B não lê o snapshot da empresa A');
select set_config('request.jwt.claims','{"sub":"e1412100-0000-4000-8000-000000000004","role":"authenticated"}',true);
select throws_ok($$select public.eva_academy_snapshot('e1412100-0000-4000-8000-000000000010')$$,'42501',null,'sem academy.learn o snapshot é negado');
reset role;

select * from finish();
rollback;
