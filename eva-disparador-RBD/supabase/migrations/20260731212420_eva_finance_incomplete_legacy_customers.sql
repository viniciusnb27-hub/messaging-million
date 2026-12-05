-- Preserve historical legacy customers that do not yet have a CPF/CNPJ.
alter table public.eva_finance_customers
  drop constraint if exists eva_finance_customers_empresa_id_document_key;

create unique index if not exists eva_finance_customers_empresa_document_present_key
  on public.eva_finance_customers (empresa_id, document)
  where document is not null;