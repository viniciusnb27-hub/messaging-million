-- 20261031241600: a prontidão devolve featureFlags.portalPopupFilaVideo (só esta chave).
-- Dados sintéticos, sem chamada externa.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email, email_confirmed_at) values
  ('e1000000-0000-4000-8000-000000000001', 'popup-a@example.invalid', now())
on conflict(id) do nothing;
insert into public.profiles(id, active) values ('e1000000-0000-4000-8000-000000000001', true)
on conflict(id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('e2000000-0000-4000-8000-000000000001', 'Popup fila A', 'popup-fila-a', true),
  ('e2000000-0000-4000-8000-000000000002', 'Popup fila B', 'popup-fila-b', true)
on conflict(id) do update set active = true;
insert into public.eva_products(id, code, name, status)
values ('e3000000-0000-4000-8000-000000000001', 'MOBIMEDICAL', 'MobiMedical', 'active')
on conflict(code) do update set status = 'active';
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('e4000000-0000-4000-8000-000000000001', 'Popup A', 'e1000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('e5000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001', 'Popup A stage', 'e2000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, pipeline_id, stage_id, contact_name, empresa_id) values
  ('e6000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000001', 'Popup paciente A', 'e2000000-0000-4000-8000-000000000001');
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status) values
  ('e2000000-0000-4000-8000-000000000001', 'e6000000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000001', 'ACTIVE')
on conflict(empresa_id, client_id) do update set user_id = excluded.user_id, status = 'ACTIVE';

select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.portal_popup_fila_video'),
  false, 'a flag nasce desligada');

select set_config('request.jwt.claim.sub', 'e1000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
set local role authenticated;
select extensions.is((public.eva_clinic_patient_readiness('e2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), null) -> 'featureFlags' ->> 'portalPopupFilaVideo'), 'false', 'flag desligada devolve false');
select extensions.is(
  (select array_agg(k order by k) from jsonb_object_keys(
    public.eva_clinic_patient_readiness('e2000000-0000-4000-8000-000000000001',
      (select id from public.eva_products where code = 'MOBIMEDICAL'), null) -> 'featureFlags') k),
  array['portalPopupFilaVideo'], 'featureFlags traz só esta chave');

reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('e2000000-0000-4000-8000-000000000001', 'eva.portal_popup_fila_video', true),
  ('e2000000-0000-4000-8000-000000000002', 'eva.portal_popup_fila_video', true);
set local role authenticated;
select extensions.is((public.eva_clinic_patient_readiness('e2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), null) -> 'featureFlags' ->> 'portalPopupFilaVideo'), 'true', 'flag ligada na empresa do paciente devolve true');
do $$ begin
  perform set_config('test.popup_b', coalesce(public.eva_clinic_patient_readiness('e2000000-0000-4000-8000-000000000002', (select id from public.eva_products where code = 'MOBIMEDICAL'), null) -> 'featureFlags' ->> 'portalPopupFilaVideo', 'ausente'), true);
exception when others then perform set_config('test.popup_b', 'erro', true);
end $$;
select extensions.isnt(current_setting('test.popup_b'), 'true',
  'paciente da empresa A não recebe a flag ligada da empresa B');

reset role;
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'e2000000-0000-4000-8000-000000000001' and flag_key = 'eva.portal_popup_fila_video';
set local role authenticated;
select extensions.is((public.eva_clinic_patient_readiness('e2000000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'), null) -> 'featureFlags' ->> 'portalPopupFilaVideo'), 'false',
  'desligada na empresa A continua false mesmo com B ligada');
reset role;

select * from extensions.finish();
rollback;
