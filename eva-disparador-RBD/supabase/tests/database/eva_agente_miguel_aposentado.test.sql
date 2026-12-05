-- Synthetic, rollback-only (20261026752000, decisão do dono de 26/10): o Miguel fica RETIRED,
-- sem apagar a versão imutável. Sem dado real.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select is((select count(*)::integer from public.eva_agent_versions
  where agent_key='eva_finance_miguel' and lifecycle_status<>'RETIRED'),0,
  'no Miguel version is left outside RETIRED after the migrations');
select ok((select pg_get_constraintdef(c.oid) from pg_constraint c
  where c.conrelid='public.eva_agent_versions'::regclass and pg_get_constraintdef(c.oid) ilike '%lifecycle_status%' limit 1)
  like '%RETIRED%','RETIRED is a valid lifecycle status');

insert into public.crm_empresas(id,name,slug,active) values ('e9090000-0000-0000-0000-000000000010','Miguel Tenant','miguel-tenant',true);
insert into public.eva_agent_versions(id,empresa_id,agent_key,version,name,lifecycle_status,prompt_hash,immutable)
 values ('e9090000-0000-0000-0000-000000000101','e9090000-0000-0000-0000-000000000010','eva_finance_miguel',1,
  'Miguel — Agente Financeiro da EVA','TESTED','sha256:synthetic',true);
-- O mesmo UPDATE da migration.
update public.eva_agent_versions set lifecycle_status='RETIRED', updated_at=now()
 where agent_key='eva_finance_miguel' and lifecycle_status in ('DRAFT','TESTED') and customer_facing=false;
select is((select lifecycle_status from public.eva_agent_versions where id='e9090000-0000-0000-0000-000000000101'),'RETIRED',
  'an immutable TESTED Miguel version can be retired');
select throws_ok($$delete from public.eva_agent_versions where id='e9090000-0000-0000-0000-000000000101'$$,
  null,null,'the version is never deleted');

select * from finish();
rollback;
