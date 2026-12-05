-- Provisionamento self-service: isolamento entre clientes criados pelo assistente.
-- O dono convidado de A, depois de ligado, vê só A; não vê B; não usa as RPCs da
-- plataforma (nem para ligar o próprio cliente); o admin lista os dois.
-- Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
select plan(13);

create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;
grant execute on function pg_temp.visible(text) to authenticated;

insert into public.crm_empresas (id, name, slug, active) values
  ('98205000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 205', 'pgtap-gf205-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98205000-0000-4000-8000-0000000000a1', 'admin@pgtapgf205.test', '{"full_name":"Admin"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98205000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98205000-0000-4000-8000-0000000000a1', 'PLATFORM_ADMIN', 'ACTIVE');
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 205'
on conflict (product_id) do update set enabled = true;

create or replace function pg_temp.payload(p_slug text) returns jsonb language sql as $$
  select jsonb_build_object(
    'vertical', 'patrimonio', 'slug', p_slug, 'displayName', 'Cliente ' || p_slug,
    'reason', 'pgTAP 205', 'operatorEmpresaId', '98205000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'CLIENTE ' || upper(p_slug)),
    'domains', jsonb_build_array(jsonb_build_object('hostname', 'gestao.' || p_slug || '.test', 'kind', 'APP')),
    'owner', jsonb_build_object('email', 'dono@' || p_slug || '.test'));
$$;
create or replace function pg_temp.tid(p_slug text) returns uuid language sql as $$
  select id from gestor.platform_tenants where slug = p_slug;
$$;
grant execute on function pg_temp.payload(text) to authenticated;
grant execute on function pg_temp.tid(text) to authenticated;

set local role authenticated;
set local request.jwt.claims to '{"sub":"98205000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select ok(bool_and(gestor.platform_provision_tenant(pg_temp.payload(s)) is not null), 'dois clientes provisionados')
from (values ('gf205-a'), ('gf205-b')) v(s);
select ok(bool_and((gestor.platform_set_tenant_enabled(pg_temp.tid(s), true, 'pgTAP 205') ->> 'open')::boolean),
  'os dois ligados e abertos')
from (values ('gf205-a'), ('gf205-b')) v(s);
select is(
  (select count(*)::integer from jsonb_array_elements(gestor.platform_list_tenants()) t
   where t ->> 'slug' in ('gf205-a', 'gf205-b')),
  2, 'admin lista os dois clientes'
);
reset role;
set local request.jwt.claims to '';

-- Dono de A cria a conta com o e-mail do convite (confirmado): vira OWNER de A.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98205000-0000-4000-8000-0000000000b1', 'dono@gf205-a.test', '{"full_name":"Dono A"}', now());

select is(
  (select count(*)::integer from gestor.organization_memberships m join gestor.organizations o on o.id = m.organization_id
   where m.profile_id = '98205000-0000-4000-8000-0000000000b1' and m.status = 'ACTIVE'),
  1, 'convite vira vínculo só em A'
);

set local role authenticated;
set local request.jwt.claims to '{"sub":"98205000-0000-4000-8000-0000000000b1","role":"authenticated"}';
select is(pg_temp.visible($$select 1 from gestor.organizations where slug = 'gf205-a'$$), 1, 'dono de A vê A');
select is(pg_temp.visible($$select 1 from gestor.organizations where slug = 'gf205-b'$$), 0, 'dono de A não vê B');
select is(pg_temp.visible($$select 1 from gestor.platform_tenants where slug = 'gf205-b'$$), 0,
  'dono de A não vê o tenant de B');
select is(pg_temp.visible($$select 1 from gestor.tenant_domains where hostname = 'gestao.gf205-b.test'$$), 0,
  'dono de A não vê domínio de B');
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.tid('gf205-a'), false, 'Tentativa')$$,
  '42501', null, 'dono de A não liga/desliga nem o próprio cliente pela plataforma');
select throws_ok($$select gestor.platform_list_tenants()$$, '42501', null, 'dono de A não lista clientes');
select throws_ok($$select gestor.platform_resend_owner_invite(pg_temp.tid('gf205-b'), 'dono@gf205-a.test', 7)$$,
  '42501', null, 'dono de A não se convida para B');
reset role;

-- Desligar B não fecha A.
set local role authenticated;
set local request.jwt.claims to '{"sub":"98205000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(gestor.platform_set_tenant_enabled(pg_temp.tid('gf205-b'), false, 'pgTAP 205') ->> 'open', 'false',
  'admin desliga B');
set local request.jwt.claims to '{"sub":"98205000-0000-4000-8000-0000000000b1","role":"authenticated"}';
select is(pg_temp.visible($$select 1 from gestor.organizations where slug = 'gf205-a'$$), 1,
  'desligar B não fecha A');
reset role;

select * from finish();
rollback;
