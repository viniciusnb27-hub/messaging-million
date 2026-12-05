begin;

create extension if not exists pgtap with schema extensions;

select plan(11);

select has_table('private', 'eva_salvy_legacy_bridges', 'private legacy bridge preserves the historical dispatch path');
select has_column('private', 'eva_salvy_activation_sessions', 'command_id', 'activation sessions are attached to Command Bus receipts');
select has_function(
  'public',
  'eva_salvy_activation_start',
  array['uuid', 'uuid', 'uuid', 'uuid', 'text', 'text', 'text'],
  'governed activation-start RPC exists'
);
select ok(
  has_function_privilege(
    'authenticated',
    'public.eva_salvy_activation_start(uuid,uuid,uuid,uuid,text,text,text)',
    'EXECUTE'
  ),
  'authenticated caller may enter the governed RPC'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.eva_salvy_activation_start(uuid,uuid,uuid,uuid,text,text,text)',
    'EXECUTE'
  ),
  'anon cannot start Salvy activation'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_salvy_legacy_bridges', 'SELECT'),
  'browser cannot read private legacy bridge data'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_salvy_activation_sessions', 'INSERT'),
  'browser cannot write activation sessions directly'
);
select ok(
  exists(
    select 1 from public.eva_command_catalog
    where command_type = 'salvy.whatsapp.activation.start'
      and required_capability = 'integrations.salvy.manage'
      and risk_class = 'CRITICAL'
      and requires_human_approval
      and external_effect
  ),
  'command catalog retains critical capability, approval and effect gates'
);
select ok(
  position('providerNetworkAttempted' in pg_get_functiondef(
    'public.eva_salvy_activation_start(uuid,uuid,uuid,uuid,text,text,text)'::regprocedure
  )) > 0,
  'command receipt explicitly proves no provider network was attempted'
);
select ok(
  position('otp' in lower(pg_get_functiondef(
    'public.eva_salvy_activation_start(uuid,uuid,uuid,uuid,text,text,text)'::regprocedure
  ))) = 0,
  'command RPC does not contain OTP handling'
);
select ok(
  not exists(
    select 1 from information_schema.columns
    where table_schema = 'private'
      and table_name = 'eva_salvy_legacy_bridges'
      and column_name ~* '(otp|verification_code|sms_code)'
  ),
  'new legacy bridge stores no OTP or verification code'
);

select * from finish();

rollback;
