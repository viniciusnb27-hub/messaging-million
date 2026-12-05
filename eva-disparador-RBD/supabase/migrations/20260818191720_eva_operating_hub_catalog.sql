begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('operations.control-note.upsert','OPERATIONS','CONTROL_NOTE','UPSERT_RECORD','org.read','MEDIUM',false,false),
  ('academy.progress-note.upsert','PEOPLE','ACADEMY_PROGRESS','UPSERT_RECORD','org.read','MEDIUM',false,false),
  ('academy.certification-note.upsert','PEOPLE','ACADEMY_CERTIFICATION','UPSERT_RECORD','org.manage','HIGH',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

commit;
