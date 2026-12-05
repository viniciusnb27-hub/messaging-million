-- Repair drift from partially applied finance migrations. All finance RPCs
-- require an authenticated EVA identity; trigger helpers remain internal.
do $repair$
declare
  function_record record;
  signature text;
begin
  for function_record in
    select namespace.nspname, procedure.proname, procedure.oid
      from pg_proc procedure
      join pg_namespace namespace on namespace.oid = procedure.pronamespace
     where namespace.nspname in ('public', 'private')
       and procedure.proname like 'eva_finance_%'
  loop
    signature := format(
      '%I.%I(%s)',
      function_record.nspname,
      function_record.proname,
      pg_get_function_identity_arguments(function_record.oid)
    );
    execute format('revoke all on function %s from public, anon', signature);
    if function_record.nspname = 'public' then
      execute format('grant execute on function %s to authenticated', signature);
    end if;
  end loop;
end
$repair$;

revoke all on function private.eva_finance_audit(uuid, text, text, uuid, text, jsonb, jsonb)
  from authenticated;
revoke all on function private.eva_finance_validate_contract_scope()
  from authenticated;
revoke all on function private.eva_finance_create_wallet_entry_from_commission()
  from authenticated;

grant execute on function private.eva_finance_can_access(uuid, boolean)
  to authenticated;
grant execute on function private.eva_finance_is_c_level(uuid)
  to authenticated;

do $verify$
declare
  anonymous_finance_functions integer;
begin
  select count(*) into anonymous_finance_functions
    from pg_proc procedure
    join pg_namespace namespace on namespace.oid = procedure.pronamespace
   where namespace.nspname in ('public', 'private')
     and procedure.proname like 'eva_finance_%'
     and has_function_privilege('anon', procedure.oid, 'execute');

  if anonymous_finance_functions <> 0 then
    raise exception 'Finance ACL repair failed: % functions remain executable by anon',
      anonymous_finance_functions;
  end if;
end
$verify$;
