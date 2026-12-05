-- Phase-1 voice receipts predate the canonical message/conversation and egress
-- linkage required by the durable worker. They are intentionally unclaimable
-- and must not be replayed after voice activation, because doing so could
-- duplicate a customer interaction. Close only that legacy, incomplete shape.
begin;

update private.eva_voice_transcription_jobs
set state = 'skipped',
    processed_at = coalesce(processed_at, now()),
    claimed_at = null,
    claim_token = null,
    last_error_category = 'skipped',
    last_safe_error = 'legacy_unlinked_voice_receipt',
    updated_at = now()
where state = 'captured'
  and provider = 'uazapi'
  and created_at < timestamptz '2026-08-30 00:00:00+00'
  and (
    incoming_message_id is null
    or conversation_id is null
    or agent_id is null
    or egress_authorization_id is null
  );

commit;
