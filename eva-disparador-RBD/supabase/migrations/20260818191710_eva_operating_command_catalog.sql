-- Complete generic workspace command types for the EVA Operating System surfaces.
begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('crm.configuration.upsert','CRM','CONFIGURATION','UPSERT_RECORD','sales.pipeline.manage','HIGH',true,false),
  ('work.project.upsert','WORK','PROJECT','UPSERT_RECORD','org.manage','HIGH',false,false),
  ('work.notification.upsert','WORK','NOTIFICATION','UPSERT_RECORD','org.manage','MEDIUM',false,false),
  ('automation.workflow-note.upsert','AUTOMATION','WORKFLOW_NOTE','UPSERT_RECORD','orchestration.read','MEDIUM',false,false),
  ('integrations.registry.upsert','INTEGRATIONS','INTEGRATION','UPSERT_RECORD','integrations.read','HIGH',true,false),
  ('integrations.mcp-note.upsert','INTEGRATIONS','MCP_CONTROL','UPSERT_RECORD','integrations.read','HIGH',true,false),
  ('integrations.notion-note.upsert','INTEGRATIONS','NOTION_CONTROL','UPSERT_RECORD','integrations.read','HIGH',true,false),
  ('governance.policy-note.upsert','GOVERNANCE','POLICY_NOTE','UPSERT_RECORD','executive.read','HIGH',true,false),
  ('governance.rollout-note.upsert','GOVERNANCE','ROLLOUT_NOTE','UPSERT_RECORD','executive.read','HIGH',true,false),
  ('governance.incident-note.upsert','SECURITY','INCIDENT_NOTE','UPSERT_RECORD','executive.read','HIGH',false,false),
  ('finance.close-note.upsert','FINANCE','CLOSE_NOTE','UPSERT_RECORD','finance.closing.manage','HIGH',true,false),
  ('finance.intercompany-note.upsert','FINANCE','INTERCOMPANY','UPSERT_RECORD','finance.management.manage','HIGH',true,false),
  ('finance.planning-note.upsert','FINANCE','PLANNING_NOTE','UPSERT_RECORD','finance.planning.read','MEDIUM',false,false),
  ('franchise.bi-note.upsert','FRANCHISE','BI_NOTE','UPSERT_RECORD','franchise.read.all','MEDIUM',false,false),
  ('management.bi-note.upsert','STRATEGY','BI_NOTE','UPSERT_RECORD','bi.executive.read','MEDIUM',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

commit;
