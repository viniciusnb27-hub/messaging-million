-- The authenticated portal calls public SECURITY DEFINER entrypoints only.
-- Those entrypoints need to compose the private beneficiary authorization
-- helper; authenticated still has no USAGE on schema private, so this grant
-- does not make the helper callable as a browser/Data API RPC surface.
begin;

grant execute on function private.eva_can_operate_beneficiary(uuid,uuid,uuid,uuid)
  to authenticated;

commit;
