-- Keep authenticated callers on the narrow public RPC surface. The private
-- schema remains intentionally unavailable to authenticated; these wrappers must
-- therefore execute as their owner while the private functions continue to
-- validate auth.uid(), C-Level capability, tenant scope, and explicit intent.
begin;

create or replace function public.eva_clinic_auth_reconcile_preview(
  p_empresa_id uuid,
  p_cpf text
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_clinic_auth_reconcile_snapshot(p_empresa_id, p_cpf);
$$;

create or replace function public.eva_clinic_auth_reconcile_confirm(
  p_empresa_id uuid,
  p_user_id uuid,
  p_client_id uuid,
  p_expected_fingerprint text,
  p_reason text,
  p_idempotency_key uuid
) returns jsonb
language sql
security definer
set search_path = ''
as $$
  select private.eva_clinic_auth_reconcile_confirm(
    p_empresa_id,
    p_user_id,
    p_client_id,
    p_expected_fingerprint,
    p_reason,
    p_idempotency_key
  );
$$;

-- No caller needs direct privileges on implementation functions; USAGE on the
-- private schema remains revoked from authenticated and service_role.
revoke all on function private.eva_clinic_auth_reconcile_snapshot(uuid, text)
  from public, anon, authenticated, service_role;
revoke all on function private.eva_clinic_auth_reconcile_confirm(uuid, uuid, uuid, text, text, uuid)
  from public, anon, authenticated, service_role;

revoke all on function public.eva_clinic_auth_reconcile_preview(uuid, text)
  from public, anon, service_role;
grant execute on function public.eva_clinic_auth_reconcile_preview(uuid, text)
  to authenticated;
revoke all on function public.eva_clinic_auth_reconcile_confirm(uuid, uuid, uuid, text, text, uuid)
  from public, anon, service_role;
grant execute on function public.eva_clinic_auth_reconcile_confirm(uuid, uuid, uuid, text, text, uuid)
  to authenticated;

commit;
