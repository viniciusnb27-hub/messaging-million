-- Before/after equivalence for 20261020010100_eva_escala_rls_custo.sql.
-- The test seeds two companies, their conversations and messages, and seven
-- personas. It records what each persona sees through RLS with the rewritten
-- policies ("after"), turns the policies of conversations and messages back
-- into their original expressions inside this transaction ("before"), records
-- again, and requires both snapshots to be identical. Everything rolls back.
begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(24);

-- Companies and personas.
insert into public.crm_empresas (id, name, slug, active) values
  ('00000000-0000-4000-8000-00000000e5a1', 'Escala Equiv A', 'escala-equiv-a-test', true),
  ('00000000-0000-4000-8000-00000000e5b1', 'Escala Equiv B', 'escala-equiv-b-test', true);

create temporary table escala_persona (label text primary key, user_id uuid) on commit drop;
insert into escala_persona values
  ('seller_a', '00000000-0000-4000-8000-00000000e501'),
  ('franchise_manager_b', '00000000-0000-4000-8000-00000000e502'),
  ('multi_ab', '00000000-0000-4000-8000-00000000e503'),
  ('c_level', '00000000-0000-4000-8000-00000000e504'),
  ('admin', '00000000-0000-4000-8000-00000000e505'),
  ('deactivated_a', '00000000-0000-4000-8000-00000000e506'),
  ('anon', null);

insert into auth.users (id, email)
select user_id, label || '@escala-equiv.example.test' from escala_persona where user_id is not null
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
select user_id, label, label || '@escala-equiv.example.test', label <> 'deactivated_a'
from escala_persona where user_id is not null
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role)
select p.user_id, r.role::public.app_role
from escala_persona p
join (values ('seller_a', 'seller'), ('franchise_manager_b', 'franchise_manager'),
  ('multi_ab', 'seller'), ('c_level', 'c_level'), ('admin', 'admin'),
  ('deactivated_a', 'seller')) r(label, role) on r.label = p.label
on conflict do nothing;
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
select m.empresa_id::uuid, p.user_id, m.role, true
from escala_persona p
join (values
  ('seller_a', '00000000-0000-4000-8000-00000000e5a1', 'seller'),
  ('franchise_manager_b', '00000000-0000-4000-8000-00000000e5b1', 'operator'),
  ('multi_ab', '00000000-0000-4000-8000-00000000e5a1', 'seller'),
  ('multi_ab', '00000000-0000-4000-8000-00000000e5b1', 'seller'),
  ('deactivated_a', '00000000-0000-4000-8000-00000000e5a1', 'seller')) m(label, empresa_id, role)
  on m.label = p.label
on conflict (empresa_id, user_id) do update set active = true;

-- One agent per company, two conversations per company, one message each.
insert into public.agents (id, user_id, name, status, empresa_id) values
  ('00000000-0000-4000-8000-00000000ea01', '00000000-0000-4000-8000-00000000e501', 'Equiv A', 'active',
   '00000000-0000-4000-8000-00000000e5a1'),
  ('00000000-0000-4000-8000-00000000eb01', '00000000-0000-4000-8000-00000000e502', 'Equiv B', 'active',
   '00000000-0000-4000-8000-00000000e5b1');
insert into public.conversations (id, agent_id, empresa_id, contact_number, status) values
  ('00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ea01',
   '00000000-0000-4000-8000-00000000e5a1', '5541990000001', 'active'),
  ('00000000-0000-4000-8000-00000000ca02', '00000000-0000-4000-8000-00000000ea01',
   '00000000-0000-4000-8000-00000000e5a1', '5541990000002', 'active'),
  ('00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000eb01',
   '00000000-0000-4000-8000-00000000e5b1', '5541990000003', 'active'),
  ('00000000-0000-4000-8000-00000000cb02', '00000000-0000-4000-8000-00000000eb01',
   '00000000-0000-4000-8000-00000000e5b1', '5541990000004', 'active');
insert into public.messages (conversation_id, role, content)
select id, 'user', 'equiv' from public.conversations
where id in ('00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ca02',
  '00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000cb02');

create temporary table escala_seen (phase text, label text, conversations uuid[], messages uuid[])
  on commit drop;

create function pg_temp.escala_snapshot(p_phase text) returns void language plpgsql as $$
declare
  p record;
  v_conversations uuid[];
  v_messages uuid[];
begin
  for p in select * from escala_persona loop
    perform set_config('request.jwt.claims', case when p.user_id is null then ''
      else json_build_object('sub', p.user_id, 'role', 'authenticated')::text end, true);
    perform set_config('role', case when p.user_id is null then 'anon' else 'authenticated' end, true);
    -- A role without a table grant (anon, after API hardening) sees nothing.
    begin
      select coalesce(array_agg(c.id order by c.id), '{}') into v_conversations
      from public.conversations c
      where c.id in ('00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ca02',
        '00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000cb02');
      select coalesce(array_agg(m.id order by m.id), '{}') into v_messages
      from public.messages m
      where m.conversation_id in ('00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ca02',
        '00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000cb02');
    exception when insufficient_privilege then
      v_conversations := '{}';
      v_messages := '{}';
    end;
    perform set_config('role', 'none', true);
    insert into escala_seen values (p_phase, p.label, v_conversations, v_messages);
  end loop;
  perform set_config('request.jwt.claims', '', true);
end $$;

select pg_temp.escala_snapshot('after');

-- Undo the rewrite of 20261020010100 on conversations and messages.
create function pg_temp.escala_original(p_expr text) returns text language sql immutable as $$
  select regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(p_expr,
    '\( SELECT eva_patient_auth_session_gate\(\) AS eva_patient_auth_session_gate\)',
    'eva_patient_auth_session_gate()', 'g'),
    '\( SELECT private\.eva_profile_is_active\(\( SELECT auth\.uid\(\) AS uid\)\) AS eva_profile_is_active\)',
    'private.eva_profile_is_active(( SELECT auth.uid() AS uid))', 'g'),
    '\(NOT \( SELECT private\.eva_portal_enforcement_enabled\(\) AS eva_portal_enforcement_enabled\)\)',
    '(NOT private.eva_portal_enforcement_enabled())', 'g'),
    '\( SELECT private\.eva_is_portal_session\(\( SELECT auth\.uid\(\) AS uid\), \(\( SELECT auth\.jwt\(\) AS jwt\) ->> ''session_id''::text\)\) AS eva_is_portal_session\)',
    'private.eva_is_portal_session(auth.uid(), (auth.jwt() ->> ''session_id''::text))', 'g'),
    '\( SELECT private\.has_role\(\( SELECT auth\.uid\(\) AS uid\), (''[a-z_]+''::app_role)\) AS has_role\)',
    'private.has_role(( SELECT auth.uid() AS uid), \1)', 'g'),
    '\(([a-z_]+\.)?empresa_id = ANY \(\( SELECT private\.crm_accessible_empresa_ids\(\) AS crm_accessible_empresa_ids\)::uuid\[\]\)\)',
    'private.crm_has_empresa_access(\1empresa_id)', 'g')
$$;

do $$
declare
  p record;
  v_qual text;
  v_check text;
begin
  for p in
    select pol.polname, pol.polrelid,
      pg_get_expr(pol.polqual, pol.polrelid) as qual,
      pg_get_expr(pol.polwithcheck, pol.polrelid) as with_check
    from pg_policy pol
    where pol.polrelid in ('public.conversations'::regclass, 'public.messages'::regclass)
  loop
    v_qual := pg_temp.escala_original(p.qual);
    v_check := pg_temp.escala_original(p.with_check);
    if v_qual is distinct from p.qual and v_check is distinct from p.with_check then
      execute format('alter policy %I on %s using (%s) with check (%s)', p.polname, p.polrelid::regclass, v_qual, v_check);
    elsif v_qual is distinct from p.qual then
      execute format('alter policy %I on %s using (%s)', p.polname, p.polrelid::regclass, v_qual);
    elsif v_check is distinct from p.with_check then
      execute format('alter policy %I on %s with check (%s)', p.polname, p.polrelid::regclass, v_check);
    end if;
  end loop;
end $$;

select ok(
  not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename in ('conversations', 'messages')
      and (coalesce(qual, '') || coalesce(with_check, '')) ~ 'crm_accessible_empresa_ids|SELECT eva_patient_auth_session_gate'
  ),
  'the "before" policies of conversations and messages are the original expressions'
);

select pg_temp.escala_snapshot('before');

select is(
  (select a.conversations from escala_seen a where a.phase = 'after' and a.label = p.label),
  (select b.conversations from escala_seen b where b.phase = 'before' and b.label = p.label),
  p.label || ': same conversations before and after'
) from escala_persona p order by p.label;
select is(
  (select a.messages from escala_seen a where a.phase = 'after' and a.label = p.label),
  (select b.messages from escala_seen b where b.phase = 'before' and b.label = p.label),
  p.label || ': same messages before and after'
) from escala_persona p order by p.label;

-- The fixture is not trivial: tenant isolation actually separates people.
select is((select cardinality(conversations) from escala_seen where phase = 'after' and label = 'admin'), 4,
  'admin sees the four conversations of both companies');
select is((select conversations from escala_seen where phase = 'after' and label = 'anon'), '{}'::uuid[],
  'anon sees no conversation');
select is((select conversations from escala_seen where phase = 'after' and label = 'deactivated_a'), '{}'::uuid[],
  'a deactivated profile sees no conversation');
select ok(
  not ((select conversations from escala_seen where phase = 'after' and label = 'seller_a')
    && array['00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000cb02']::uuid[]),
  'the seller of company A sees nothing of company B'
);
select ok(
  not ((select conversations from escala_seen where phase = 'after' and label = 'franchise_manager_b')
    && array['00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ca02']::uuid[]),
  'the franchise manager of company B sees nothing of company A'
);

-- private.crm_accessible_empresa_ids(): shape and the empty answers.
select ok(
  (select provolatile = 's' and prosecdef and proconfig @> array['search_path=""']
   from pg_proc where oid = 'private.crm_accessible_empresa_ids()'::regprocedure),
  'crm_accessible_empresa_ids is STABLE SECURITY DEFINER with an empty search_path'
);
select ok(
  not has_function_privilege('anon', 'private.crm_accessible_empresa_ids()', 'EXECUTE')
  and not exists (
    select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
    where p.oid = 'private.crm_accessible_empresa_ids()'::regprocedure
      and acl.grantee = 0 and acl.privilege_type = 'EXECUTE'
  ),
  'crm_accessible_empresa_ids is revoked from anon and public'
);
select is(
  (select cardinality(private.crm_accessible_empresa_ids())), 0,
  'no session: empty empresa set'
);
select set_config('request.jwt.claims',
  json_build_object('sub', '00000000-0000-4000-8000-00000000e506', 'role', 'authenticated')::text, true);
select is(
  (select cardinality(private.crm_accessible_empresa_ids())), 0,
  'deactivated profile: empty empresa set'
);
select set_config('request.jwt.claims', '', true);

select * from finish();
rollback;
