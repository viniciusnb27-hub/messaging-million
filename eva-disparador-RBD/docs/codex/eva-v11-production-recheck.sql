-- READ-ONLY production recheck. Run before DB1 and save output as evidence.

select current_database() as database_name, now() as checked_at;

select version, name
from supabase_migrations.schema_migrations
order by version desc
limit 30;

select n.nspname as schema_name, c.relname as object_name, c.relkind
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where (n.nspname = 'private' and c.relname like 'eva_%')
   or (n.nspname = 'public' and c.relname in (
     'crm_leads','pipeline_stages','commercial_teams','commercial_team_members',
     'eva_finance_payables','eva_finance_receivables','eva_finance_contracts',
     'eva_finance_payments','eva_finance_sales_allocations','eva_finance_commission_rules',
     'eva_finance_franchise_programs','eva_product_access'
   ))
order by schema_name, object_name;

select table_name, column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public'
  and table_name in (
    'crm_leads','pipeline_stages','commercial_teams','commercial_team_members',
    'eva_finance_payables','eva_finance_receivables','eva_finance_contracts',
    'eva_finance_payments','eva_finance_sales_allocations','eva_finance_commission_rules',
    'eva_finance_franchise_programs','eva_product_access'
  )
order by table_name, ordinal_position;

select extname, extversion
from pg_extension
where extname in ('pgmq','pgtap');

select pronamespace::regnamespace::text as schema_name, proname,
       pg_get_function_identity_arguments(oid) as args
from pg_proc
where proname like 'eva_%'
   or proname in ('crm_claim_next_lead','crm_set_seller_presence')
order by schema_name, proname, args;
