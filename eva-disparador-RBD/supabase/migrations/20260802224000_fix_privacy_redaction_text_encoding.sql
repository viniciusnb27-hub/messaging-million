begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Preserve the immutable production history and correct the legacy UTF-8
-- mojibake through a forward-only migration.
CREATE OR REPLACE FUNCTION public.redact_historical_clinic_credentials_for_service()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  redacted_count integer := 0;
BEGIN
  WITH redacted AS (
    UPDATE public.messages message
    SET content = '[Mensagem removida por conter credencial clínica insegura.]'
    WHERE message.content IS NOT NULL
      AND message.content ~* '(login|usu[aá]rio)[^\n]{0,80}cpf'
      AND message.content ~* '(senha|password)[^\n]{0,80}cpf'
    RETURNING message.id
  )
  SELECT count(*)::integer INTO redacted_count FROM redacted;

  INSERT INTO private.operational_audit_events (
    event_type,
    subject_type,
    detail
  ) VALUES (
    'clinic_credentials_redacted',
    'message',
    jsonb_build_object('redacted_count', redacted_count)
  );

  RETURN redacted_count;
END;
$function$;

REVOKE ALL ON FUNCTION public.redact_historical_clinic_credentials_for_service()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.redact_historical_clinic_credentials_for_service()
  TO service_role;

commit;
