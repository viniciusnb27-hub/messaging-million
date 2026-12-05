-- Claiming support for the private CRM -> ERP delivery worker.
-- This migration intentionally follows CRM -> ERP commercial integration, which
-- creates public.erp_integration_outbox.
-- It is additive and safe when a legacy environment already provisioned the worker.
ALTER TABLE public.erp_integration_outbox
  ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
  ADD COLUMN IF NOT EXISTS claim_token uuid;

CREATE INDEX IF NOT EXISTS erp_integration_outbox_claim_idx
  ON public.erp_integration_outbox (status, next_attempt_at, created_at)
  WHERE status IN ('pending', 'failed', 'processing');

CREATE OR REPLACE FUNCTION public.claim_erp_integration_outbox(
  p_limit integer,
  p_worker_id uuid
)
RETURNS SETOF public.erp_integration_outbox
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 OR p_worker_id IS NULL THEN
    RAISE EXCEPTION 'invalid_claim_request';
  END IF;

  RETURN QUERY
  WITH eligible AS (
    SELECT id
    FROM public.erp_integration_outbox
    WHERE attempts < 10
      AND (
        (status IN ('pending', 'failed') AND next_attempt_at <= now())
        OR (status = 'processing' AND (claimed_at IS NULL OR claimed_at < now() - interval '10 minutes'))
      )
    ORDER BY created_at
    FOR UPDATE SKIP LOCKED
    LIMIT p_limit
  ), claimed AS (
    UPDATE public.erp_integration_outbox outbox
    SET status = 'processing',
        attempts = outbox.attempts + 1,
        claimed_at = now(),
        claim_token = p_worker_id,
        updated_at = now(),
        last_error = CASE
          WHEN outbox.status = 'processing' THEN coalesce(outbox.last_error, 'worker_claim_recovered')
          ELSE outbox.last_error
        END
    FROM eligible
    WHERE outbox.id = eligible.id
    RETURNING outbox.*
  )
  SELECT * FROM claimed;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_erp_integration_outbox(integer, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_erp_integration_outbox(integer, uuid) TO service_role;
