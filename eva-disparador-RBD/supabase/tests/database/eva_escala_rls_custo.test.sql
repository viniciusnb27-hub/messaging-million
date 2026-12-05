begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(9);

select ok(
  (select prosecdef from pg_proc where oid = 'private.crm_accessible_empresa_ids()'::regprocedure),
  'the accessible-empresa set runs as definer, like crm_has_empresa_access'
);
select ok(
  not has_function_privilege('anon', 'private.crm_accessible_empresa_ids()', 'EXECUTE'),
  'anon cannot call the accessible-empresa set'
);
select hasnt_function('private', 'eva_escala_rls_rewrite', array['text', 'regclass'],
  'the rewrite helper is dropped');
select ok(
  not exists (
    select 1 from pg_policies
    where schemaname in ('public', 'private')
      and (coalesce(qual, '') ~ '(?<!SELECT )eva_patient_auth_session_gate\(\)'
        or coalesce(with_check, '') ~ '(?<!SELECT )eva_patient_auth_session_gate\(\)')
  ),
  'the patient session gate runs once per statement in every policy'
);
select ok(
  not exists (
    select 1 from pg_policies
    where schemaname in ('public', 'private')
      and coalesce(qual, '') ~ '(?<!SELECT )private\.eva_is_portal_session\(auth\.uid\(\)'
  ),
  'the portal session check runs once per statement in every policy'
);
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'conversations' and policyname = 'crm_tenant_isolation'
      and qual like '%crm_accessible_empresa_ids%' and qual not like '%crm_has_empresa_access%'
  ),
  'conversation tenant isolation uses the per-statement empresa set'
);

-- Same answer as crm_has_empresa_access for a member, a stranger and nobody.
insert into auth.users (id, email)
values ('00000000-0000-4000-8000-0000000e5ca1', 'escala-member@example.test'),
       ('00000000-0000-4000-8000-0000000e5ca2', 'escala-stranger@example.test')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
values ('00000000-0000-4000-8000-0000000e5ca1', 'Escala Member', 'escala-member@example.test', true),
       ('00000000-0000-4000-8000-0000000e5ca2', 'Escala Stranger', 'escala-stranger@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active)
values ('00000000-0000-4000-8000-0000000e5ce1', 'Escala A', 'escala-a-test', true),
       ('00000000-0000-4000-8000-0000000e5ce2', 'Escala B', 'escala-b-test', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
values ('00000000-0000-4000-8000-0000000e5ce1', '00000000-0000-4000-8000-0000000e5ca1', 'seller', true);

create temporary table escala_check(label text, same boolean) on commit drop;
do $$
declare
  u record;
begin
  for u in select * from (values
    ('member', '00000000-0000-4000-8000-0000000e5ca1'),
    ('stranger', '00000000-0000-4000-8000-0000000e5ca2'),
    ('nobody', null)) v(label, sub)
  loop
    perform set_config('request.jwt.claims',
      case when u.sub is null then '' else json_build_object('sub', u.sub, 'role', 'authenticated')::text end, true);
    insert into escala_check
    select u.label, (
      select coalesce(array_agg(e.id order by e.id), '{}'::uuid[])
      from public.crm_empresas e where private.crm_has_empresa_access(e.id)
    ) = (
      select coalesce(array_agg(x order by x), '{}'::uuid[])
      from unnest(private.crm_accessible_empresa_ids()) x
    );
  end loop;
  perform set_config('request.jwt.claims', '', true);
end $$;

select ok((select same from escala_check where label = 'member'), 'member: same empresas as crm_has_empresa_access');
select ok((select same from escala_check where label = 'stranger'), 'stranger: same empresas as crm_has_empresa_access');
select ok((select same from escala_check where label = 'nobody'), 'no session: same empresas as crm_has_empresa_access');

select * from finish();
rollback;
