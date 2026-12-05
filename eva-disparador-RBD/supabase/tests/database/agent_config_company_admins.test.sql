-- RLS de public.agent_config: admin e c_level da empresa A editam a config dos agentes de A;
-- operator, seller e membro inativo ficam com 0 linhas; ninguém de fora de A lê nem edita a de A,
-- e o admin de A não lê nem edita a de B; admin não cria nem apaga config de outro autor.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(22);

insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('e5000000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-autor@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-admin@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-clevel@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-operator@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000005','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-seller@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000006','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-inativo@example.test','x',now(),'{}','{}',now(),now()),
 ('e5000000-0000-4000-8000-000000000007','00000000-0000-0000-0000-000000000000','authenticated','authenticated','cfg-autor-b@example.test','x',now(),'{}','{}',now(),now())
on conflict(id) do nothing;
insert into public.profiles(id,name,email,active)
select u.id, 'Cfg ' || right(u.id::text, 1), u.email, true from auth.users u where u.id::text like 'e5000000-%'
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('e5000000-0000-4000-8000-000000000010','Config A','agent-config-a',true),
 ('e5000000-0000-4000-8000-000000000020','Config B','agent-config-b',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000001','operator','{}',true),
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000002','admin','{}',true),
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000003','c_level','{}',true),
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000004','operator','{}',true),
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000005','seller','{}',true),
 ('e5000000-0000-4000-8000-000000000010','e5000000-0000-4000-8000-000000000006','admin','{}',false),
 ('e5000000-0000-4000-8000-000000000020','e5000000-0000-4000-8000-000000000007','admin','{}',true)
on conflict(empresa_id,user_id) do update set role=excluded.role, active=excluded.active;

insert into public.agents(id,user_id,name,type,status,empresa_id) values
 ('e5000000-0000-4000-8000-000000000031','e5000000-0000-4000-8000-000000000001','Agente A','prospecting','active','e5000000-0000-4000-8000-000000000010'),
 ('e5000000-0000-4000-8000-000000000032','e5000000-0000-4000-8000-000000000007','Agente B','prospecting','active','e5000000-0000-4000-8000-000000000020');
insert into public.agent_config(agent_id,first_prospecting_message,prospecting_messages) values
 ('e5000000-0000-4000-8000-000000000031','Msg A','["Msg A"]'::jsonb),
 ('e5000000-0000-4000-8000-000000000032','Msg B','["Msg B"]'::jsonb);

create temp table _r(n int) on commit drop;
grant all on _r to authenticated;

-- admin de A
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
set local role authenticated;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031'),1,'admin de A lê a config de A');
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000032'),0,'admin de A não lê a config de B');
with u as (update public.agent_config set first_prospecting_message='Admin A' where agent_id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),1,'admin de A edita a config de A');
delete from _r;
with u as (update public.agent_config set first_prospecting_message='Invasao' where agent_id='e5000000-0000-4000-8000-000000000032' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'admin de A não edita a config de B');
delete from _r;
select throws_ok($$insert into public.agent_config(agent_id) values ('e5000000-0000-4000-8000-000000000031')$$,'42501',null,'admin não cria config');
with d as (delete from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from d;
select is((select n from _r limit 1),0,'admin não apaga config de outro autor');
delete from _r;
reset role;

-- c_level de A
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000003","role":"authenticated"}',true);
set local role authenticated;
with u as (update public.agent_config set first_prospecting_message='CLevel A' where agent_id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),1,'c_level de A edita a config de A');
delete from _r;
reset role;

-- operator de A (não é o autor)
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000004","role":"authenticated"}',true);
set local role authenticated;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031'),0,'operator de A fica com 0 linhas');
with u as (update public.agent_config set first_prospecting_message='Operator' where agent_id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'operator de A não edita');
delete from _r;
reset role;

-- seller de A
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000005","role":"authenticated"}',true);
set local role authenticated;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031'),0,'seller de A fica com 0 linhas');
reset role;

-- admin inativo de A
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000006","role":"authenticated"}',true);
set local role authenticated;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031'),0,'membro inativo é negado');
reset role;

-- o criador do agente continua editando (policy antiga)
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
with u as (update public.agent_config set first_prospecting_message='Autor' where agent_id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),1,'o criador do agente continua editando');
delete from _r;
reset role;

-- admin de B não alcança a config de A
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000007","role":"authenticated"}',true);
set local role authenticated;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000031'),0,'admin de B não lê a config de A');
reset role;

-- public.agents: UPDATE pela mesma regra (agents:manage) e retry exige devices:manage
select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000003","role":"authenticated"}',true);
-- private.* não é acessível ao papel authenticated: confere as capacidades antes de trocar de papel (auth.uid() vem do claim).
select ok(private.user_has_empresa_capability('e5000000-0000-4000-8000-000000000003','e5000000-0000-4000-8000-000000000010','agents:manage'),'c_level de A tem agents:manage');
select ok(not private.user_has_empresa_capability('e5000000-0000-4000-8000-000000000003','e5000000-0000-4000-8000-000000000010','devices:manage'),'c_level de A não tem devices:manage (retry de job fica negado)');
set local role authenticated;
with u as (update public.agents set name='Agente A c_level' where id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),1,'c_level de A atualiza o agente de A');
delete from _r;
with u as (update public.agents set name='Invasao c_level' where id='e5000000-0000-4000-8000-000000000032' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'c_level de A não atualiza o agente de B');
delete from _r;
with u as (update public.agent_config set first_prospecting_message='Invasao' where agent_id='e5000000-0000-4000-8000-000000000032' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'c_level de A não edita a config de B');
delete from _r;
select is((select count(*)::int from public.agent_config where agent_id='e5000000-0000-4000-8000-000000000032'),0,'c_level de A não lê a config de B');
reset role;

select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
set local role authenticated;
with u as (update public.agents set name='Agente A admin' where id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),1,'admin de A atualiza o agente de A');
delete from _r;
reset role;

select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000005","role":"authenticated"}',true);
set local role authenticated;
with u as (update public.agents set name='Seller' where id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'seller de A não atualiza o agente');
delete from _r;
reset role;

select set_config('request.jwt.claims','{"sub":"e5000000-0000-4000-8000-000000000006","role":"authenticated"}',true);
set local role authenticated;
with u as (update public.agents set name='Inativo' where id='e5000000-0000-4000-8000-000000000031' returning 1)
insert into _r select count(*) from u;
select is((select n from _r limit 1),0,'membro inativo não atualiza o agente');
delete from _r;
reset role;

select * from finish();
rollback;
