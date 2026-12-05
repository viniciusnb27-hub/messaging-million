begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Tenant hardening for child records whose tenant is owned by a parent row.
-- Existing permissive role policies remain intact; this restrictive layer
-- requires the caller to have an active membership in the parent company.

drop policy if exists crm_tenant_isolation on public.messages;
create policy crm_tenant_isolation on public.messages
  as restrictive for all to authenticated
  using (
    exists (
      select 1
      from public.conversations conversation
      where conversation.id = messages.conversation_id
        and private.crm_has_empresa_access(conversation.empresa_id)
    )
  )
  with check (
    exists (
      select 1
      from public.conversations conversation
      where conversation.id = messages.conversation_id
        and private.crm_has_empresa_access(conversation.empresa_id)
    )
  );

drop policy if exists crm_tenant_isolation on public.seller_group_members;
create policy crm_tenant_isolation on public.seller_group_members
  as restrictive for all to authenticated
  using (
    exists (
      select 1
      from public.seller_groups seller_group
      where seller_group.id = seller_group_members.group_id
        and private.crm_has_empresa_access(seller_group.empresa_id)
    )
  )
  with check (
    exists (
      select 1
      from public.seller_groups seller_group
      where seller_group.id = seller_group_members.group_id
        and private.crm_has_empresa_access(seller_group.empresa_id)
    )
  );

commit;
