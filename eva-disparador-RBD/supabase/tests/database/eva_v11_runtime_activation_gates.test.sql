begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

select has_table('private','eva_v11_runtime_activation_gates','release runtime gate table exists');
select has_table('private','eva_v11_runtime_activation_audit','release runtime gate audit exists');
select has_function('private','eva_v11_runtime_gate_enabled',array['uuid','text'],'runtime gate helper exists');
select has_function('public','eva_admin_set_runtime_gate',array['uuid','text','boolean','text'],'service-role gate command exists');
select has_function('public','eva_admin_runtime_gate_status',array['uuid'],'service-role gate status exists');
select ok(not has_function_privilege('anon','public.eva_admin_set_runtime_gate(uuid,text,boolean,text)','EXECUTE'),'anon cannot change runtime gates');
select ok(not has_function_privilege('authenticated','public.eva_admin_set_runtime_gate(uuid,text,boolean,text)','EXECUTE'),'authenticated browser cannot change runtime gates');
select ok(has_function_privilege('service_role','public.eva_admin_set_runtime_gate(uuid,text,boolean,text)','EXECUTE'),'service role can change runtime gates');

set local session_replication_role = replica;
insert into public.crm_empresas(id,name,slug,active)
values('00000000-0000-0000-0000-000000009901','V11 Gate Test','v11-gate-test',true);
set local session_replication_role = origin;

select is(private.eva_v11_runtime_gate_enabled('00000000-0000-0000-0000-000000009901','finance_posting'),false,'finance posting fails closed when no gate row exists');
insert into private.eva_v11_runtime_activation_gates(empresa_id,gate_key,enabled,reason)
values('00000000-0000-0000-0000-000000009901','finance_posting',true,'pgTAP enable');
select is(private.eva_v11_runtime_gate_enabled('00000000-0000-0000-0000-000000009901','finance_posting'),true,'finance posting can be explicitly enabled');
update private.eva_v11_runtime_activation_gates set enabled=false,reason='pgTAP disable'
where empresa_id='00000000-0000-0000-0000-000000009901' and gate_key='finance_posting';
select is(private.eva_v11_runtime_gate_enabled('00000000-0000-0000-0000-000000009901','finance_posting'),false,'runtime gate can be rolled back immediately');

select * from finish();
rollback;
