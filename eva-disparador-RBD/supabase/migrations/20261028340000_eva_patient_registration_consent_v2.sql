-- Sign-up consent v2 (owner, 2026-10-26): the checkbox text now also says that
-- the registration data (even if incomplete), phone, care history, purchases and
-- conversations are kept for 5 years. The receipt must prove which text each
-- person accepted, so v2 is a new version id and v1 stays valid for sign-ups
-- already in flight and for the history. Forward-only: relaxes the two
-- consent_version checks to {v1, v2} and the two functions that validate the
-- version (self-registration request and the native registration reserve),
-- rewriting only that comparison in their current definitions.
begin;

do $$
declare
  c record;
  f record;
  v_def text;
  v_new text;
  v_fixed integer := 0;
begin
  for c in
    select con.conrelid::regclass as rel, con.conname
      from pg_catalog.pg_constraint con
     where con.conrelid in (
             'private.eva_patient_self_registration_challenges'::regclass,
             'private.eva_patient_self_registration_consents'::regclass)
       and con.contype = 'c'
       and pg_catalog.pg_get_constraintdef(con.oid) like '%consent_version%portal-patient-registration-v1%'
  loop
    execute format('alter table %s drop constraint %I', c.rel, c.conname);
    execute format(
      'alter table %s add constraint %I check (consent_version in (%L, %L))',
      c.rel, c.conname, 'portal-patient-registration-v1', 'portal-patient-registration-v2');
    v_fixed := v_fixed + 1;
  end loop;
  if v_fixed <> 2 then
    raise exception 'registration consent v2: expected 2 consent_version checks, found %', v_fixed;
  end if;

  v_fixed := 0;
  for f in
    select p.oid
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname in ('public', 'private')
       and (p.prosrc like '%p_consent_version is distinct from ''portal-patient-registration-v1''%'
         or p.prosrc like '%p_payload->>''consent_version'' is distinct from ''portal-patient-registration-v1''%')
  loop
    v_def := pg_catalog.pg_get_functiondef(f.oid);
    v_new := replace(v_def,
      'p_consent_version is distinct from ''portal-patient-registration-v1''',
      'coalesce(p_consent_version, '''') <> all (array[''portal-patient-registration-v1'', ''portal-patient-registration-v2''])');
    v_new := replace(v_new,
      'p_payload->>''consent_version'' is distinct from ''portal-patient-registration-v1''',
      'coalesce(p_payload->>''consent_version'', '''') <> all (array[''portal-patient-registration-v1'', ''portal-patient-registration-v2''])');
    if v_new = v_def then
      raise exception 'registration consent v2: function % was not rewritten', f.oid::regprocedure;
    end if;
    execute v_new;
    v_fixed := v_fixed + 1;
  end loop;
  if v_fixed <> 2 then
    raise exception 'registration consent v2: expected 2 functions, rewrote %', v_fixed;
  end if;
end
$$;

commit;
