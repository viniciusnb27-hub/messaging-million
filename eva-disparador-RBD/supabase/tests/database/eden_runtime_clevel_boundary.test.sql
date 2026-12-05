begin;

select plan(5);

select ok(
  to_regprocedure('private.eva_eden_can_read(uuid)') is not null,
  'Eden read authorization function exists'
);

select ok(
  position('c_level' in pg_get_functiondef('private.eva_eden_can_read(uuid)'::regprocedure)) > 0,
  'Eden read authorization explicitly supports c_level'
);

select ok(
  position('operator' in pg_get_functiondef('private.eva_eden_can_read(uuid)'::regprocedure)) = 0,
  'operator is not an Eden read role'
);

select ok(
  not has_function_privilege('anon', 'private.eva_eden_can_read(uuid)', 'EXECUTE'),
  'anonymous role cannot execute Eden authorization helper'
);

select ok(
  has_function_privilege('authenticated', 'private.eva_eden_can_read(uuid)', 'EXECUTE'),
  'authenticated RLS can evaluate the Eden authorization helper'
);

select * from finish();
rollback;
