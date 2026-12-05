ALTER TABLE public.sellers
  ADD COLUMN IF NOT EXISTS approved boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS approved_at timestamptz,
  ADD COLUMN IF NOT EXISTS approved_by text,
  ADD COLUMN IF NOT EXISTS approved_reason text;

CREATE INDEX IF NOT EXISTS idx_sellers_approved ON public.sellers(approved);
CREATE INDEX IF NOT EXISTS idx_sellers_approved_not_blocked
  ON public.sellers(approved, blocked_until)
  WHERE approved = true;

UPDATE public.sellers
SET
  approved = CASE
    WHEN compliance_status = 'safe'
      AND (blocked_until IS NULL OR blocked_until <= now())
      AND score_total >= 90
      AND current_level >= 3
      AND simulations_passed >= 2
      AND crm_completion_rate >= 100
    THEN true
    ELSE false
  END,
  approved_at = CASE
    WHEN
      compliance_status = 'safe'
      AND (blocked_until IS NULL OR blocked_until <= now())
      AND score_total >= 90
      AND current_level >= 3
      AND simulations_passed >= 2
      AND crm_completion_rate >= 100
    THEN now()
    ELSE NULL
  END,
  approved_reason = CASE
    WHEN
      compliance_status = 'safe'
      AND (blocked_until IS NULL OR blocked_until <= now())
      AND score_total >= 90
      AND current_level >= 3
      AND simulations_passed >= 2
      AND crm_completion_rate >= 100
    THEN 'Aprovado automaticamente por migracao inicial'
    ELSE NULL
  END;
