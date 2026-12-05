begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create index if not exists ai_llm_usage_agent_id_idx
  on public.ai_llm_usage (agent_id);

create index if not exists ai_llm_usage_conversation_id_idx
  on public.ai_llm_usage (conversation_id);

create index if not exists ai_sales_events_agent_id_idx
  on public.ai_sales_events (agent_id);

create index if not exists ai_sales_events_lead_id_idx
  on public.ai_sales_events (lead_id);

create index if not exists ai_sales_events_campaign_id_idx
  on public.ai_sales_events (campaign_id);

commit;
