begin;

create extension if not exists pgtap with schema extensions;

select plan(16);

select has_function(
  'public', 'eva_salvy_device_dispatch_readiness', array['uuid'],
  'send paths have one server-side Salvy readiness check'
);
select has_function(
  'public', 'eva_salvy_activation_confirm_connected', array['uuid', 'text'],
  'activation completes through a provider-evidence RPC'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_device_dispatch_readiness(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_device_dispatch_readiness(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_device_dispatch_readiness(uuid)', 'EXECUTE'),
  'only the server-side workers read dispatch readiness'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_activation_confirm_connected(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_activation_confirm_connected(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_activation_confirm_connected(uuid,text)', 'EXECUTE'),
  'a browser cannot mark a Salvy activation as completed'
);

select ok(private.eva_salvy_phones_match('+5541999994160', '5541999994160'), 'E.164 and digits match');
select ok(
  private.eva_salvy_phones_match('+5541999994160', '554199994160@s.whatsapp.net'),
  'a WhatsApp JID without the ninth digit matches the Salvy number'
);
select ok(not private.eva_salvy_phones_match('+5541999994160', '5541999994161'), 'a different number never matches');
select ok(not private.eva_salvy_phones_match('+5541999994160', null), 'a missing provider phone never matches');
select ok(not private.eva_salvy_phones_match('', ''), 'two empty values are not evidence');

select ok(
  position('eva_salvy_phones_match(v_item.e164, p_connected_phone)' in pg_get_functiondef(
    'public.eva_salvy_activation_confirm_connected(uuid,text)'::regprocedure
  )) > 0,
  'completion requires the connected phone to equal the allocated Salvy number'
);
select ok(
  position('connected_phone_mismatch' in pg_get_functiondef(
    'public.eva_salvy_activation_confirm_connected(uuid,text)'::regprocedure
  )) > 0,
  'a mismatched phone is recorded and does not complete the activation'
);
select ok(
  position('''salvy_activation_incomplete''' in pg_get_functiondef(
    'public.eva_salvy_device_dispatch_readiness(uuid)'::regprocedure
  )) > 0
  and position('''ready'', true, ''salvyLinked'', false' in pg_get_functiondef(
    'public.eva_salvy_device_dispatch_readiness(uuid)'::regprocedure
  )) > 0,
  'Salvy-backed devices wait for activation while devices without a Salvy link stay ready'
);
select ok(
  position('to_regclass(''public.salvy_numbers'')' in pg_get_functiondef(
    'public.eva_salvy_device_dispatch_readiness(uuid)'::regprocedure
  )) > 0,
  'the legacy dispatch path is checked only where its table exists'
);

select set_config('request.jwt.claim.role', 'service_role', true);
select is(
  public.eva_salvy_device_dispatch_readiness(gen_random_uuid()),
  jsonb_build_object('ready', true, 'salvyLinked', false),
  'a device with no Salvy allocation is ready to send'
);

select has_trigger(
  'private', 'eva_salvy_activation_sessions', 'eva_salvy_expire_stale_open_activation',
  'a stale open activation expires before a new attempt for the same number'
);
select ok(
  position('''SALVY_NUMBER_ALLOCATED'', ''SALVY_NUMBER_ALLOCATION''' in pg_get_functiondef(
    'public.eva_salvy_allocate_number(uuid,uuid,uuid,uuid,text,text)'::regprocedure
  )) > 0,
  'number allocation writes a complete ledger row'
);

select * from finish();

rollback;
