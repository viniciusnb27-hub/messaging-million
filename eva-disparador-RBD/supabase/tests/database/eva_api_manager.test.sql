begin;

create extension if not exists pgtap with schema extensions;

select plan(22);

select has_table('private', 'eva_api_clients', 'credentials live in private');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_api_clients'::regclass),
  'credentials table has RLS on'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_api_clients', 'SELECT'),
  'signed-in users cannot read credentials directly'
);
select ok(
  not has_table_privilege('service_role', 'private.eva_api_clients', 'SELECT'),
  'service role cannot read credentials directly'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_api_client_list(uuid)', 'EXECUTE'),
  'signed-in users can call the list, which checks Diretoria'
);
select ok(
  not has_function_privilege('anon', 'public.eva_api_client_list(uuid)', 'EXECUTE'),
  'anonymous callers cannot list'
);
select ok(
  not has_function_privilege('anon',
    'public.eva_api_client_create(uuid,uuid,text,text,text[],timestamptz)', 'EXECUTE'),
  'anonymous callers cannot create'
);
select ok(
  not has_function_privilege('anon', 'public.eva_api_partner_list(uuid)', 'EXECUTE'),
  'anonymous callers cannot list partners'
);
select ok(
  not has_function_privilege('anon', 'public.eva_api_partner_create(uuid,text)', 'EXECUTE'),
  'anonymous callers cannot create partners'
);
select throws_ok(
  $$ select public.eva_api_partner_create(gen_random_uuid(), 'Parceiro') $$,
  '42501',
  'API-MANAGER-403',
  'partner creation requires the Diretoria gate'
);
select throws_ok(
  $$ select public.eva_api_client_create(gen_random_uuid(), gen_random_uuid(), null, 'sandbox', array['usage.read'], null) $$,
  '42501',
  'API-MANAGER-403',
  'credential creation requires the Diretoria gate before reading the partner'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_api_secret_new()', 'EXECUTE'),
  'secret generator is not callable from the API'
);
select ok(
  position('secret_hash' in pg_get_functiondef(
    'private.eva_api_client_json(private.eva_api_clients)'::regprocedure)) = 0,
  'the public shape never carries the hash'
);
select ok(
  position('eva_api_manager_require' in pg_get_functiondef(
    'public.eva_api_client_authorize(uuid,uuid)'::regprocedure)) > 0,
  'authorize checks Diretoria'
);
select ok(
  position('eva_api_manager_require' in pg_get_functiondef(
    'public.eva_api_client_rotate_secret(uuid,uuid)'::regprocedure)) > 0,
  'rotate checks Diretoria'
);
select throws_ok(
  $$select public.eva_api_client_list(gen_random_uuid())$$,
  '42501',
  'API-MANAGER-403',
  'no session means no access'
);

select ok(
  not has_table_privilege('authenticated', 'private.eva_api_partners', 'SELECT'),
  'partners are not readable directly'
);
select ok(
  not has_table_privilege('service_role', 'private.eva_api_access_tokens', 'SELECT'),
  'tokens are not readable directly'
);
select ok(
  has_function_privilege('service_role',
    'public.eva_api_token_issue(text,text,text,text[])', 'EXECUTE'),
  'the token Edge can issue'
);
select ok(
  not has_function_privilege('authenticated',
    'public.eva_api_token_issue(text,text,text,text[])', 'EXECUTE'),
  'signed-in users cannot issue tokens'
);
select ok(
  not has_function_privilege('anon', 'public.eva_api_token_introspect(text)', 'EXECUTE'),
  'anonymous callers cannot introspect'
);
select is(
  public.eva_api_token_introspect('missing')->>'active',
  'false',
  'an unknown token is inactive'
);

select * from finish();

rollback;
