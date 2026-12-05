begin;
create extension if not exists pgtap with schema extensions;
select plan(19);

-- Identidades sinteticas: gestor (admin da empresa), vendedor A (no Academy),
-- vendedor B (sem matricula) e um usuario de fora da empresa.
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('e1700000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','trilha-gestor@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1700000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','trilha-vendedor-a@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1700000-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','trilha-vendedor-b@example.test','not-used',now(),'{}','{}',now(),now()),
 ('e1700000-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','trilha-fora@example.test','not-used',now(),'{}','{}',now(),now())
on conflict(id) do nothing;
insert into public.profiles(id,name,email,active) values
 ('e1700000-0000-4000-8000-000000000001','Trilha Gestor','trilha-gestor@example.test',true),
 ('e1700000-0000-4000-8000-000000000002','Trilha Vendedor A','trilha-vendedor-a@example.test',true),
 ('e1700000-0000-4000-8000-000000000003','Trilha Vendedor B','trilha-vendedor-b@example.test',true),
 ('e1700000-0000-4000-8000-000000000004','Trilha Fora','trilha-fora@example.test',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('e1700000-0000-4000-8000-000000000010','Trilha Synthetic','trilha-synthetic',true),
 ('e1700000-0000-4000-8000-000000000011','Trilha Outra','trilha-outra',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('e1700000-0000-4000-8000-000000000010','e1700000-0000-4000-8000-000000000001','admin','{}',true),
 ('e1700000-0000-4000-8000-000000000010','e1700000-0000-4000-8000-000000000002','seller','{}',true),
 ('e1700000-0000-4000-8000-000000000010','e1700000-0000-4000-8000-000000000003','seller','{}',true)
on conflict(empresa_id,user_id) do update set active=true, role=excluded.role;

-- Conteudo: catalogo Yatta (dois modulos MobiMedical e um geral), um modulo
-- proprio da empresa e um de outra empresa (nao pode aparecer).
insert into academy.training_modules(id,external_id,title,slug,description,"order",cover_type,product_code,empresa_id) values
 ('e1700000-0000-4000-8000-000000000101','trilha-mm-1','MM 1','trilha-mm-1','x',1,'card','MOBIMEDICAL',null),
 ('e1700000-0000-4000-8000-000000000102','trilha-mm-2','MM 2','trilha-mm-2','x',2,'card','MOBIMEDICAL',null),
 ('e1700000-0000-4000-8000-000000000103','trilha-geral-1','Geral 1','trilha-geral-1','x',3,'card',null,null),
 ('e1700000-0000-4000-8000-000000000104','trilha-propria-1','Propria 1','trilha-propria-1','x',4,'card',null,'e1700000-0000-4000-8000-000000000010'),
 ('e1700000-0000-4000-8000-000000000105','trilha-outra-1','Outra 1','trilha-outra-1','x',5,'card','MOBIMEDICAL','e1700000-0000-4000-8000-000000000011');
insert into academy.lessons(id,external_id,module_id,title,content,"order") values
 ('e1700000-0000-4000-8000-000000000201','l1','e1700000-0000-4000-8000-000000000101','Aula 1','x',1),
 ('e1700000-0000-4000-8000-000000000202','l2','e1700000-0000-4000-8000-000000000101','Aula 2','x',2);

-- Vendedor A no Academy: o trigger link_eva_user liga pelo id do usuario da EVA.
insert into academy.profiles(id,central_user_id,name,email)
values('e1700000-0000-4000-8000-000000000301','e1700000-0000-4000-8000-000000000002','Vendedor A Academy','trilha-vendedor-a@example.test');
insert into academy.sellers(id,profile_id,score_total,current_level,approved)
values('e1700000-0000-4000-8000-000000000401','e1700000-0000-4000-8000-000000000301',72.4,2,false);
insert into academy.seller_module_progress(seller_id,module_id,status,progress,completed_at) values
 ('e1700000-0000-4000-8000-000000000401','e1700000-0000-4000-8000-000000000101','completed',100,now()),
 ('e1700000-0000-4000-8000-000000000401','e1700000-0000-4000-8000-000000000102','in_progress',40,null);
insert into academy.seller_lesson_progress(seller_id,lesson_id) values
 ('e1700000-0000-4000-8000-000000000401','e1700000-0000-4000-8000-000000000201'),
 ('e1700000-0000-4000-8000-000000000401','e1700000-0000-4000-8000-000000000202');

select has_column('academy','training_modules','product_code','training_modules ganha product_code');
select has_column('academy','training_modules','empresa_id','training_modules ganha empresa_id');
select throws_ok(
  $$update academy.training_modules set product_code = 'NAO_EXISTE' where id = 'e1700000-0000-4000-8000-000000000103'$$,
  '23503', null, 'product_code so aceita produto de eva_products');
select is(
  (select user_id from academy.profiles where id = 'e1700000-0000-4000-8000-000000000301'),
  'e1700000-0000-4000-8000-000000000002'::uuid,
  'perfil do Academy ligado ao usuario da EVA');
select ok(
  (select prosecdef from pg_proc where oid = 'public.eva_academy_team_progress(uuid)'::regprocedure),
  'eva_academy_team_progress e SECURITY DEFINER');
select ok(
  not has_function_privilege('anon', 'public.eva_academy_team_progress(uuid)', 'execute'),
  'anon nao executa eva_academy_team_progress');
select ok(
  has_function_privilege('authenticated', 'public.eva_academy_team_progress(uuid)', 'execute'),
  'authenticated executa eva_academy_team_progress');
select ok(
  not has_schema_privilege('authenticated', 'academy', 'usage'),
  'schema academy segue fechado para authenticated');
select is(
  (select count(*)::integer from academy.eva_lead_release_policies
    where empresa_id = 'e1700000-0000-4000-8000-000000000010'),
  0, 'trava de leads segue sem politica (off)');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"e1700000-0000-4000-8000-000000000001","role":"authenticated"}',true);

select is(
  (select count(*)::integer from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where trilha in ('MOBIMEDICAL','GERAL')),
  6, 'gestor ve 3 pessoas x 2 trilhas');
select results_eq(
  $$select modules_total, modules_completed, lessons_completed, score_total, current_level, approved, enrolled
    from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000002' and trilha = 'MOBIMEDICAL'$$,
  $$values (2, 1, 2, 72, 2, false, true)$$,
  'vendedor A: 1 de 2 modulos MobiMedical, 2 aulas, nota 72, nivel 2');
select results_eq(
  $$select modules_total, modules_completed, lessons_completed
    from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000002' and trilha = 'GERAL'$$,
  $$values (2, 0, 0)$$,
  'trilha geral soma o catalogo Yatta e o conteudo proprio da empresa');
select is(
  (select count(*)::integer from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000002'),
  2, 'conteudo de outra empresa nao cria trilha nem conta modulo');
select is(
  (select modules_total from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000002' and trilha = 'MOBIMEDICAL'),
  2, 'modulo MobiMedical de outra empresa fica fora');
select ok(
  (select last_activity_at is not null from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000002' and trilha = 'MOBIMEDICAL'),
  'vendedor A tem ultima atividade');
select results_eq(
  $$select enrolled, modules_completed, score_total
    from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')
    where seller_user_id = 'e1700000-0000-4000-8000-000000000003' and trilha = 'MOBIMEDICAL'$$,
  $$values (false, 0, null::integer)$$,
  'vendedor B aparece como nao matriculado');

select set_config('request.jwt.claims','{"sub":"e1700000-0000-4000-8000-000000000003","role":"authenticated"}',true);
select is(
  (select array_agg(distinct seller_user_id)
    from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')),
  array['e1700000-0000-4000-8000-000000000003'::uuid],
  'vendedor ve so a si');

select set_config('request.jwt.claims','{"sub":"e1700000-0000-4000-8000-000000000004","role":"authenticated"}',true);
select throws_ok(
  $$select * from public.eva_academy_team_progress('e1700000-0000-4000-8000-000000000010')$$,
  '42501', null, 'quem nao e da empresa nao le');

select throws_ok(
  $$select * from academy.sellers$$,
  '42501', null, 'authenticated nao le academy direto');

select * from finish();
rollback;
