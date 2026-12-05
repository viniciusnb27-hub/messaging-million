-- Completed registration intentionally scrubs its transient delivery route.
-- Authorize first-trial consent through the durable native account scope,
-- preserving the completed consent/bound user and every other clinical gate.
begin;

do $migration$
declare
  target regprocedure := 'private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)'::regprocedure;
  before_row pg_catalog.pg_proc%rowtype;
  after_row pg_catalog.pg_proc%rowtype;
  definition text;
  old_clause text := 'and ch.route_empresa_id=p_empresa and ch.completed_at is not null';
  new_clause text := 'and ch.completed_at is not null
   and exists(select 1 from private.eva_patient_auth_accounts registration_account
    where registration_account.user_id=ch.bound_user_id and registration_account.empresa_id=p_empresa)';
begin
  select * into strict before_row from pg_catalog.pg_proc where oid=target;
  definition := pg_catalog.pg_get_functiondef(target);
  if (length(definition)-length(replace(definition,old_clause,'')))/length(old_clause) <> 1 then
    raise exception 'patient_trial_completed_scope_definition_mismatch';
  end if;
  execute replace(definition,old_clause,new_clause);
  select * into strict after_row from pg_catalog.pg_proc where oid=target;
  if after_row.oid is distinct from before_row.oid
    or after_row.proowner is distinct from before_row.proowner
    or after_row.proacl is distinct from before_row.proacl
    or after_row.prosecdef is distinct from before_row.prosecdef
    or after_row.proconfig is distinct from before_row.proconfig then
    raise exception 'patient_trial_completed_scope_security_changed';
  end if;
end;
$migration$;

notify pgrst, 'reload schema';
commit;
