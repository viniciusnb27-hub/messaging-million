-- READ-ONLY PREFLIGHT CONTRACT. Safe to run against production before DB1 materialization.
-- Returns failed assumptions; zero rows means the structural assumptions checked here still hold.
with required_tables(schema_name,table_name) as (
  values
    ('public','crm_empresas'),
    ('public','crm_empresa_members'),
    ('public','profiles'),
    ('public','user_roles'),
    ('public','commercial_teams'),
    ('public','commercial_team_members'),
    ('public','crm_leads'),
    ('public','pipeline_stages'),
    ('public','blast_contacts'),
    ('public','message_delivery_outbox'),
    ('public','agent_message_jobs'),
    ('public','eva_finance_contracts'),
    ('public','eva_finance_payments'),
    ('public','eva_finance_receivables'),
    ('public','eva_finance_payables'),
    ('public','eva_finance_sales_allocations'),
    ('public','eva_finance_commission_rules'),
    ('public','eva_finance_franchise_programs')
), required_columns(table_name,column_name) as (
  values
    ('crm_leads','empresa_id'),
    ('crm_leads','assigned_seller_id'),
    ('crm_leads','lifecycle_status'),
    ('commercial_teams','empresa_id'),
    ('commercial_teams','supervisor_user_id'),
    ('commercial_teams','franchise_user_id'),
    ('blast_contacts','campaign_id'),
    ('blast_contacts','status'),
    ('blast_contacts','attempt_count'),
    ('blast_contacts','claim_token'),
    ('message_delivery_outbox','idempotency_key'),
    ('message_delivery_outbox','status'),
    ('agent_message_jobs','incoming_message_id'),
    ('agent_message_jobs','status'),
    ('eva_finance_contracts','seller_user_id'),
    ('eva_finance_payments','status'),
    ('eva_finance_payments','confirmation_key'),
    ('eva_finance_receivables','net_amount_cents'),
    ('eva_finance_receivables','source_contract_id'),
    ('eva_finance_payables','due_date'),
    ('eva_finance_payables','amount_cents'),
    ('eva_finance_sales_allocations','total_entitlement_cents'),
    ('eva_finance_commission_rules','rate_bps'),
    ('eva_finance_commission_rules','payout_installments')
), missing_tables as (
  select 'missing_table' kind, format('%I.%I',r.schema_name,r.table_name) object_name
  from required_tables r
  where not exists(
    select 1 from information_schema.tables t
    where t.table_schema=r.schema_name and t.table_name=r.table_name
  )
), missing_columns as (
  select 'missing_column' kind, format('public.%I.%I',r.table_name,r.column_name) object_name
  from required_columns r
  where not exists(
    select 1 from information_schema.columns c
    where c.table_schema='public' and c.table_name=r.table_name and c.column_name=r.column_name
  )
), unexpected_v11_objects as (
  select 'unexpected_existing_v11_object' kind, format('%I.%I',n.nspname,c.relname) object_name
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname='private'
    and c.relkind in ('r','p','v','m')
    and c.relname in (
      'eva_org_units','eva_org_positions','eva_business_units','eva_finance_centers',
      'eva_finance_management_entries','eva_sales_compensation_plans','eva_hr_employee_records',
      'eva_franchise_share_entries','eva_kpi_definitions','eva_legal_tenders'
    )
), pgmq_state as (
  select
    case
      when exists(select 1 from pg_available_extensions where name='pgmq') then null
      else 'pgmq_not_available'
    end kind,
    'extension pgmq' object_name
)
select * from missing_tables
union all select * from missing_columns
union all select * from unexpected_v11_objects
union all select kind,object_name from pgmq_state where kind is not null
order by kind,object_name;

-- Business identity checks used by the candidate seed.
select 'mobimedical_company' check_name,count(*) match_count
from public.crm_empresas where slug='mobimedical-67043320000108' and active
union all
select 'ederson',count(*) from public.profiles where lower(email)=lower('yattatecnologia@gmail.com') and active
union all
select 'daniel',count(*) from public.profiles where lower(email)=lower('morphise@gmail.com') and active
union all
select 'michael',count(*) from public.profiles where lower(email)=lower('michaeldiascoach@gmail.com') and active
union all
select 'juliana',count(*) from public.profiles where lower(email)=lower('olive.julianajw@gmail.com') and active
union all
select 'home_office_team',count(*) from public.commercial_teams t join public.crm_empresas e on e.id=t.empresa_id
where e.slug='mobimedical-67043320000108' and t.name='Equipe Home Office MobiMedical' and t.active;
