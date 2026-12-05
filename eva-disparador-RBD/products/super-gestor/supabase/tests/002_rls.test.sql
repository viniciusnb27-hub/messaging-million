begin;
select plan(6);

select policies_are(
  'public',
  'organizations',
  array['organizations_member_read'],
  'organizations has expected policy'
);

select policies_are(
  'public',
  'profiles',
  array['profiles_self_read', 'profiles_self_update'],
  'profiles has self policies'
);

select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.people'::regclass), 'RLS active on people');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.contracts'::regclass), 'RLS active on contracts');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.charges'::regclass), 'RLS active on charges');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.audit_logs'::regclass), 'RLS active on audit logs');

select * from finish();
rollback;
