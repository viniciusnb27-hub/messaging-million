WITH latest_quiz AS (
  SELECT DISTINCT ON (seller_id)
    seller_id,
    compliance_failed
  FROM public.quiz_attempts
  ORDER BY seller_id, created_at DESC, id DESC
),
restored AS (
  UPDATE public.sellers AS seller
  SET compliance_status = 'safe',
    current_level = CASE
      WHEN seller.score_total < 70 THEN 0
      WHEN seller.score_total < 78 THEN 1
      WHEN seller.score_total < 85 THEN 2
      WHEN seller.score_total < 90 THEN 3
      WHEN seller.score_total < 94 THEN 4
      ELSE 5
    END,
    daily_lead_limit = CASE
      WHEN seller.score_total < 70 THEN 0
      WHEN seller.score_total < 78 THEN 3
      WHEN seller.score_total < 85 THEN 5
      WHEN seller.score_total < 90 THEN 10
      WHEN seller.score_total < 94 THEN 15
      ELSE 99
    END
  FROM latest_quiz
  WHERE seller.id = latest_quiz.seller_id
    AND seller.compliance_status = 'failed'
    AND latest_quiz.compliance_failed = false
    AND NOT EXISTS (
      SELECT 1
      FROM public.compliance_events AS event
      WHERE event.seller_id = seller.id
        AND event.resolved = false
        AND event.severity = 'critical'
    )
  RETURNING seller.id, seller.score_total
)
INSERT INTO public.seller_score_events (seller_id, source_type, delta, score_after, reason)
SELECT id, 'compliance', 0, score_total::integer, 'Compliance restaurado por prova aprovada'
FROM restored;
