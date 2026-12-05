-- Additive read-only exception for the one audited EVA owner. Existing creator
-- CRUD remains intact; this policy neither grants mutation nor broadens normal
-- company membership visibility.
begin;

create or replace function private.eva_can_select_blast_contacts_as_single_owner(
  p_campaign_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_is_active_single_owner(
           private.eva_resolve_profile_user_id(auth.uid())
         )
    and exists (
      select 1
      from public.blast_campaigns campaign
      join public.crm_empresas empresa on empresa.id = campaign.empresa_id
      where campaign.id = p_campaign_id
        and empresa.active
    );
$$;

revoke all on function private.eva_can_select_blast_contacts_as_single_owner(uuid)
  from public, anon;
grant execute on function private.eva_can_select_blast_contacts_as_single_owner(uuid)
  to authenticated;

create policy audited_single_owner_reads_active_unit_blast_contacts
  on public.blast_contacts
  for select
  to authenticated
  using (private.eva_can_select_blast_contacts_as_single_owner(campaign_id));

commit;
