begin;

create extension if not exists pgtap with schema extensions;

select plan(19);

select has_table('private', 'eva_salvy_provisioning_batches', 'Salvy provisioning batches have a private durable record');
select has_table('private', 'eva_salvy_provisioning_requests', 'each requested number has its own durable provider state');
select has_column('private', 'eva_salvy_provisioning_batches', 'request_payload', 'idempotency replay compares the original request payload');
select has_column('private', 'eva_salvy_provisioning_requests', 'reconciliation_marker', 'provider requests have a reconciliation marker persisted before dispatch');
select has_column('private', 'eva_salvy_provisioning_requests', 'attempt_key', 'provider dispatch stores its attempt key before network I/O');
select ok(
  not has_table_privilege('authenticated', 'private.eva_salvy_provisioning_requests', 'SELECT'),
  'authenticated clients cannot read the private request state directly'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_salvy_provisioning_requests', 'INSERT'),
  'authenticated clients cannot write the private request state directly'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)', 'EXECUTE'),
  'authenticated users enter through the governed request RPC'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_salvy_provision_batch_approve(uuid,text)', 'EXECUTE'),
  'C-Level approval is mediated by a database function'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_provision_claim(uuid,uuid)', 'EXECUTE'),
  'only the server-side worker claims provider dispatch'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_salvy_provision_claim(uuid,uuid)', 'EXECUTE'),
  'authenticated browser cannot claim provider dispatch'
);
select ok(
  position('jsonb_array_length(p_requests) not between 1 and 20' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) > 0,
  'request batches are limited to 20 numbers'
);
select ok(
  position('v_batch.request_payload <> p_requests' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) > 0,
  'idempotency replay rejects a changed request payload'
);
select ok(
  position('Uncertain Salvy provisioning must be reconciled before a new request' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) > 0,
  'new requests are blocked while an outcome is unknown or dispatching'
);
select ok(
  -- Desde 20261026800100: dono ou Diretoria (c_level + admin) via eva_is_chip_director.
  position('eva_is_chip_director' in pg_get_functiondef(
    'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure
  )) > 0
  and position('eva_is_c_level_owner' in pg_get_functiondef(
    'private.eva_is_chip_director(uuid)'::regprocedure
  )) > 0,
  'approval is guarded by the canonical active C-Level owner authority'
);
select ok(
  position('eva_has_capability(v_batch.empresa_id, ''integrations.salvy.manage'', v_user)' in pg_get_functiondef(
    'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure
  )) > 0,
  'approval RPC independently enforces Salvy capability for the batch tenant'
);
select ok(
  position('pg_advisory_xact_lock' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) > 0
  and position('pg_advisory_xact_lock' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) < position('select * into v_batch' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )),
  'same-key concurrent requests serialize before the replay lookup'
);
select ok(
  position('Account-wide by design' in pg_get_functiondef(
    'public.eva_salvy_provision_batch(uuid,uuid,text,text,jsonb)'::regprocedure
  )) > 0,
  'unknown and dispatching outcomes block new provisioning across the shared Salvy account'
);
select ok(
  position('attempt_count <> 0' in pg_get_functiondef(
    'public.eva_salvy_provision_claim(uuid,uuid)'::regprocedure
  )) > 0,
  'a claimed or uncertain request cannot be retried'
);

select * from finish();

rollback;
