begin;

revoke select, insert on public.privacy_subject_requests from authenticated;

revoke all on function public.request_privacy_subject_action(text, text)
  from public, anon, authenticated, service_role;

revoke all on function public.get_privacy_subject_export(text)
  from public, anon, authenticated, service_role;

revoke all on function public.set_privacy_request_legal_hold(uuid, boolean, text)
  from public, anon, authenticated, service_role;

revoke all on function public.run_data_retention(integer)
  from public, anon, authenticated, service_role;

commit;
