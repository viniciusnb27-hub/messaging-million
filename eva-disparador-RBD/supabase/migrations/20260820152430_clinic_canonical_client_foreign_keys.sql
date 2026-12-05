-- Clinic client identifiers are canonical CRM customer identifiers, not a
-- parallel patient identity.  Keep legacy rows deployable with NOT VALID,
-- while enforcing company-scoped CRM identity integrity for every new write.
-- Remote validation remains a separate, read-only preflight before these
-- constraints may be validated on historical production data.
begin;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.crm_leads'::regclass
      and conname = 'crm_leads_id_empresa_key'
  ) then
    alter table public.crm_leads
      add constraint crm_leads_id_empresa_key unique (id, empresa_id);
  end if;
end;
$$;

alter table public.eva_client_auth_links
  add constraint eva_client_auth_links_canonical_client_fk
  foreign key (client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid;

alter table public.eva_client_relationships
  add constraint eva_client_relationships_responsible_client_fk
  foreign key (responsible_client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid,
  add constraint eva_client_relationships_beneficiary_client_fk
  foreign key (beneficiary_client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid;

alter table public.eva_clinic_entitlements
  add constraint eva_clinic_entitlements_canonical_client_fk
  foreign key (client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid;

alter table public.eva_clinic_provider_bindings
  add constraint eva_clinic_provider_bindings_canonical_client_fk
  foreign key (client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid;

alter table public.eva_clinic_appointment_requests
  add constraint eva_clinic_appointment_beneficiary_client_fk
  foreign key (beneficiary_client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid,
  add constraint eva_clinic_appointment_responsible_client_fk
  foreign key (responsible_client_id, empresa_id)
  references public.crm_leads (id, empresa_id)
  not valid;

commit;
