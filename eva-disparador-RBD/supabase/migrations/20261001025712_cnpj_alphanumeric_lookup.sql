begin;

-- Keep the CRM lookup path compatible with the Receita Federal's 12-character
-- alphanumeric root plus two numeric check digits.
alter table public.crm_company_refs
  drop constraint if exists crm_company_refs_cnpj_digits_check;
alter table public.crm_company_refs
  add constraint crm_company_refs_cnpj_digits_check
  check (cnpj_digits ~ '^[A-Z0-9]{12}[0-9]{2}$');

alter table public.crm_company_events
  drop constraint if exists crm_company_events_cnpj_digits_check;
alter table public.crm_company_events
  add constraint crm_company_events_cnpj_digits_check
  check (cnpj_digits ~ '^[A-Z0-9]{12}[0-9]{2}$');

commit;
