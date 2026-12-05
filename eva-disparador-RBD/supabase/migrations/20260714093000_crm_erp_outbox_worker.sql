-- Compatibility placeholder for the legacy migration version.
-- The original worker migration preceded CRM -> ERP commercial integration and
-- could fail on a clean database because erp_integration_outbox did not exist.
-- Do not delete this version: databases may already record it in migration history.
-- The worker schema is applied after the commercial schema by
-- 20260717090000_crm_erp_outbox_worker_after_commercial.sql.
DO $$
BEGIN
  RAISE NOTICE 'ERP outbox worker deferred to 20260717090000 after commercial schema';
END;
$$;
