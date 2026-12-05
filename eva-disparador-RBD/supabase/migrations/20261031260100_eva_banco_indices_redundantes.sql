set local lock_timeout = '3s';

-- Auditoria do banco de 29/10 (itens B1 a B3). Só índices; nenhum dado muda.
--
-- B1/B2: índices btree não únicos, sem predicado nem expressão, cujas colunas
-- são iguais ou prefixo de outro índice da mesma tabela. O índice que cobre
-- atende as mesmas leituras e as FKs; cada um aqui custa só escrita.
-- Lista tirada do catálogo de produção; `if exists` porque repo e produção
-- divergem em parte dos objetos.
-- B3: FKs sem índice nas tabelas com mais de 1.000 linhas.
-- Compensação: recriar o índice apagado com o mesmo CREATE INDEX da migration
-- de origem. A tabela pedidos não é tocada (decisão registrada).

-- B1: idêntico a gestor.commission_entries_item_idx.
drop index if exists gestor.commission_entries_order_item_id_fk_idx;

-- B2: gestor.
drop index if exists gestor.assistance_request_benefits_request_idx;
drop index if exists gestor.commission_entries_organization_id_fk_idx;
drop index if exists gestor.idempotency_keys_organization_id_fk_idx;
drop index if exists gestor.import_rollback_entries_import_job_id_fk_idx;
drop index if exists gestor.seller_teams_organization_id_fk_idx;

-- B2: public.
drop index if exists public.idx_agent_devices_agent;
drop index if exists public.idx_agent_devices_device;
drop index if exists public.idx_agent_integrations_agent;
drop index if exists public.ai_llm_usage_conversation_id_idx;
drop index if exists public.crm_lead_audit_events_lead_idx;
drop index if exists public.crm_leads_empresa_idx;
drop index if exists public.email_subscriptions_empresa_idx;
drop index if exists public.eva_ads_spend_daily_empresa_date_idx;
drop index if exists public.eva_lead_duplicate_suggestions_lead_idx;

-- B3: FKs sem índice.
create index if not exists eva_telemetry_spans_connection_id_idx
  on public.eva_telemetry_spans (connection_id);
create index if not exists eva_telemetry_spans_component_id_idx
  on public.eva_telemetry_spans (component_id);
create index if not exists eva_telemetry_traces_root_component_id_idx
  on public.eva_telemetry_traces (root_component_id);
create index if not exists eva_eden_rules_source_document_id_idx
  on public.eva_eden_rules (source_document_id);
