-- EVA V11 production hardening.
-- Keeps private helper resolution deterministic without changing business behavior.

alter function private.eva_queue_dlq_name(text)
  set search_path = pg_catalog, private;

alter function private.eva_queue_payload_safe(jsonb)
  set search_path = pg_catalog, private;

alter function private.eva_management_entry_immutable()
  set search_path = pg_catalog, private;
