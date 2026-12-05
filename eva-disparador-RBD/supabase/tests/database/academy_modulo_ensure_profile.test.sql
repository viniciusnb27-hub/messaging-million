begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

-- Ids sinteticos e1412200.
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('e1412200-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-seller@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412200-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-super@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412200-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-admin@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412200-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-outsider@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412200-0000-4000-8000-000000000005','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-inactive@example.test','x',now(),'{}','{}',now(),now()),
 ('e1412200-0000-4000-8000-000000000006','00000000-0000-0000-0000-000000000000','authenticated','authenticated','mod-client@example.test','x',now(),'{}','{}',now(),now())
on conflict(id) do nothing;
insert into public.profiles(id,name,email,active) values
 ('e1412200-0000-4000-8000-000000000001','Seller','mod-seller@example.test',true),
 ('e1412200-0000-4000-8000-000000000002','Super','mod-super@example.test',true),
 ('e1412200-0000-4000-8000-000000000003','Admin','mod-admin@example.test',true),
 ('e1412200-0000-4000-8000-000000000004','Outsider','mod-outsider@example.test',true),
 ('e1412200-0000-4000-8000-000000000005','Inactive','mod-inactive@example.test',false),
 ('e1412200-0000-4000-8000-000000000006','Client','mod-client@example.test',true)
on conflict(id) do update set active=excluded.active;
insert into public.crm_empresas(id,name,slug,active) values
 ('e1412200-0000-4000-8000-000000000010','Modulo A','academy-modulo-a',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('e1412200-0000-4000-8000-000000000010','e1412200-0000-4000-8000-000000000001','seller','{}',true),
 ('e1412200-0000-4000-8000-000000000010','e1412200-0000-4000-8000-000000000002','operator','{}',true),
 ('e1412200-0000-4000-8000-000000000010','e1412200-0000-4000-8000-000000000003','operator','{}',true),
 ('e1412200-0000-4000-8000-000000000010','e1412200-0000-4000-8000-000000000005','seller','{}',true),
 ('e1412200-0000-4000-8000-000000000010','e1412200-0000-4000-8000-000000000006','operator','{}',true)
on conflict(empresa_id,user_id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('e1412200-0000-4000-8000-000000000001','seller'),
 ('e1412200-0000-4000-8000-000000000002','supervisor'),
 ('e1412200-0000-4000-8000-000000000003','admin'),
 ('e1412200-0000-4000-8000-000000000005','seller'),
 ('e1412200-0000-4000-8000-000000000006','client')
on conflict do nothing;

select ok(has_function_privilege('academy_app','academy.eva_ensure_profile(uuid,text,text,text)','execute'),'academy_app executa');
select ok(not has_function_privilege('authenticated','academy.eva_ensure_profile(uuid,text,text,text)','execute'),'authenticated nao executa');
select ok(not has_function_privilege('anon','academy.eva_ensure_profile(uuid,text,text,text)','execute'),'anon nao executa');
select ok(not has_function_privilege('service_role','academy.eva_ensure_profile(uuid,text,text,text)','execute'),'service_role nao executa');
select ok((select prosecdef and proconfig::text like '%search_path=%' from pg_proc where oid='academy.eva_ensure_profile(uuid,text,text,text)'::regprocedure),'DEFINER com search_path fixo');

-- O usuario do CI nao pode assumir academy_app; o EXECUTE de academy_app ja e conferido acima
-- (has_function_privilege). Aqui a funcao roda como dona (DEFINER), o mesmo efeito para o app.
select is((academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000001','mod-seller@example.test','Seller','seller'))->>'role','seller','colaborador ativo cria perfil seller');
select is((select count(*)::int from academy.profiles where user_id='e1412200-0000-4000-8000-000000000001'),1,'perfil criado ligado ao usuario EVA');
select academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000001','mod-seller@example.test','Seller','seller');
select is((select count(*)::int from academy.profiles p join academy.sellers s on s.profile_id=p.id where p.user_id='e1412200-0000-4000-8000-000000000001'),1,'chamar 2x nao duplica profile nem seller');
select is((academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000002','mod-super@example.test','Super','supervisor'))->>'role','manager','supervisor vira manager');
select is((academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000003','mod-admin@example.test','Admin','seller'))->>'role','admin','papel vem do banco: admin mesmo com p_role seller');
select throws_ok($$select academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000004','mod-outsider@example.test','O','seller')$$,'42501',null,'sem vinculo e recusado');
select throws_ok($$select academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000005','mod-inactive@example.test','I','seller')$$,'42501',null,'perfil inativo e recusado');
select throws_ok($$select academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000006','mod-client@example.test','C','seller')$$,'42501',null,'usuario so-cliente e recusado');
select throws_ok($$select academy.eva_ensure_profile('e1412200-0000-4000-8000-000000000001','mod-seller@example.test','S','dono')$$,'22023',null,'papel fora da lista e recusado');
-- (sem troca de papel nesta parte)

select * from finish();
rollback;
