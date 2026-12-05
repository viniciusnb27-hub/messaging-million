CREATE OR REPLACE FUNCTION public.find_blast_agent_for_reply(_device_id uuid, _phone text)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH input_phone AS (
    SELECT CASE
      WHEN regexp_replace(_phone, '\\D', '', 'g') LIKE '55%' AND length(regexp_replace(_phone, '\\D', '', 'g')) = 12
        THEN substring(regexp_replace(_phone, '\\D', '', 'g') FROM 1 FOR 4) || '9' || substring(regexp_replace(_phone, '\\D', '', 'g') FROM 5)
      ELSE regexp_replace(_phone, '\\D', '', 'g')
    END AS value
  )
  SELECT c.agent_id
  FROM public.blast_contacts bc
  JOIN public.blast_campaigns c ON c.id = bc.campaign_id
  CROSS JOIN input_phone i
  WHERE bc.sent_device_id = _device_id
    AND bc.status = 'sent'
    AND (
      CASE
        WHEN regexp_replace(bc.phone, '\\D', '', 'g') LIKE '55%' AND length(regexp_replace(bc.phone, '\\D', '', 'g')) = 12
          THEN substring(regexp_replace(bc.phone, '\\D', '', 'g') FROM 1 FOR 4) || '9' || substring(regexp_replace(bc.phone, '\\D', '', 'g') FROM 5)
        ELSE regexp_replace(bc.phone, '\\D', '', 'g')
      END
    ) = i.value
  ORDER BY bc.sent_at DESC NULLS LAST
  LIMIT 1
$$;

REVOKE ALL ON FUNCTION public.find_blast_agent_for_reply(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.find_blast_agent_for_reply(uuid, text) TO service_role;