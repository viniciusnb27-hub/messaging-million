-- Forward-only ERP provider normalization.
-- The current ERP integration is URL/key/tenant configured and therefore uses
-- the generic custom adapter type. External delivery remains governed by the
-- independent ERP external-effect control.

begin;

do $$
declare
  legacy_provider_count integer;
begin
  -- Older local histories may predate this compatibility table. Production has
  -- already applied this migration, so a missing table is safely a no-op.
  if to_regclass('public.erp_company_adapters') is null then
    return;
  end if;

  select count(*)
    into legacy_provider_count
  from public.erp_company_adapters
  where provider not in ('native', 'custom');

  if legacy_provider_count > 1 then
    raise exception 'Unexpected number of legacy ERP adapters: %', legacy_provider_count;
  end if;

  update public.erp_company_adapters
     set provider = 'custom',
         updated_at = now()
   where provider not in ('native', 'custom');

  alter table public.erp_company_adapters
    drop constraint if exists erp_company_adapters_provider_check;

  alter table public.erp_company_adapters
    add constraint erp_company_adapters_provider_check
    check (provider in ('native', 'custom'));
end;
$$;

commit;
