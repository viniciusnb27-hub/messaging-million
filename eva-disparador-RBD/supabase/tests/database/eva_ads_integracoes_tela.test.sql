-- Synthetic test of Integrações → Anúncios (migration 20261026900000). No provider is called;
-- every row (including the Vault secrets) is fixture data and rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8900000-0000-4000-8000-000000000001', 'ads-owner@example.invalid'),
  ('e8900000-0000-4000-8000-000000000002', 'ads-manager@example.invalid'),
  ('e8900000-0000-4000-8000-000000000003', 'ads-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8900000-0000-4000-8000-000000000001', true),
  ('e8900000-0000-4000-8000-000000000002', true),
  ('e8900000-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8900000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8900000-0000-4000-8000-000000000001', 'Synthetic ads owner');
insert into public.crm_empresas(id, name, slug) values
  ('e8900000-0000-4000-8000-000000000010', 'Ads fixture', 'ads-fixture'),
  ('e8900000-0000-4000-8000-000000000011', 'Ads fixture 2', 'ads-fixture-2');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8900000-0000-4000-8000-000000000010', 'e8900000-0000-4000-8000-000000000001', 'admin', true),
  ('e8900000-0000-4000-8000-000000000011', 'e8900000-0000-4000-8000-000000000001', 'admin', true),
  ('e8900000-0000-4000-8000-000000000010', 'e8900000-0000-4000-8000-000000000002', 'admin', true);

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;

-- Grants: the browser reaches only the checked screen RPCs; secrets stay in private + Vault.
select ok(not has_function_privilege('anon', 'public.eva_ads_integrations_status(uuid)', 'EXECUTE'), 'anon cannot read the status');
select ok(has_function_privilege('authenticated', 'public.eva_ads_integrations_status(uuid)', 'EXECUTE'), 'signed-in users reach the status');
select ok(not has_function_privilege('anon', 'public.eva_ads_credential_save(uuid,text,text,text)', 'EXECUTE'), 'anon cannot save a credential');
select ok(not has_function_privilege('authenticated', 'public.eva_ads_credentials_runtime(uuid,text[])', 'EXECUTE'), 'only service_role reads saved values');
select ok(not has_function_privilege('anon', 'public.eva_ads_credentials_runtime(uuid,text[])', 'EXECUTE'), 'anon never reads saved values');
select ok(has_function_privilege('service_role', 'public.eva_ads_credentials_runtime(uuid,text[])', 'EXECUTE'), 'the Edges read saved values');
select ok(not has_function_privilege('authenticated', 'public.eva_ads_integration_check_record(uuid,text,text,text,jsonb,uuid)', 'EXECUTE'), 'only the Edge records a check');
select ok(not has_table_privilege('authenticated', 'private.eva_ads_integration_credentials', 'SELECT'), 'the credential index is not readable from the browser');
select ok(not has_table_privilege('authenticated', 'private.eva_ads_integration_checks', 'SELECT'), 'the check log is not readable from the browser');
select ok((select bool_and(relrowsecurity) from pg_class where oid in (
  'private.eva_ads_integration_credentials'::regclass, 'private.eva_ads_integration_checks'::regclass)), 'new tables have RLS on');
select ok(not exists (select 1 from information_schema.columns
  where table_schema = 'private' and table_name = 'eva_ads_integration_credentials'
    and column_name in ('value', 'secret', 'secret_value')), 'the credential index has no value column');

-- Access: outsider is refused, manager reads without the last characters, Diretoria writes.
select pg_temp.act_as('e8900000-0000-4000-8000-000000000003');
select pg_temp.expect_error($$select public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')$$,
  'ads_integrations_forbidden');

select pg_temp.act_as('e8900000-0000-4000-8000-000000000002');
select is(jsonb_array_length(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->'channels'), 4,
  'four channels on the card list');
select is(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->>'diretoria', 'false',
  'a manager is not Diretoria');
select pg_temp.expect_error($$select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'EAAB-fixture-token-123456', 'Conta nova da Meta')$$, 'ads_integrations_diretoria_required');
select pg_temp.expect_error($$select public.eva_ads_integration_set_flag('e8900000-0000-4000-8000-000000000010',
  'eva.meta_ads', true, 'Ligar a Meta agora')$$, 'ads_integrations_diretoria_required');

select pg_temp.act_as('e8900000-0000-4000-8000-000000000001');
select pg_temp.expect_error($$select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'EAAB-fixture-token-123456', '')$$, 'ads_integrations_reason_required');
select pg_temp.expect_error($$select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'SUPABASE_SERVICE_ROLE_KEY', 'x-fixture-value-123', 'Tentando outro segredo')$$, 'ads_integrations_unknown_credential');
select pg_temp.expect_error($$select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'GOOGLE_ADS_CUSTOMER_ID', '12345', 'Conta do Google')$$, 'ads_integrations_credential_invalid');
select pg_temp.expect_error($$select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'com espaco no meio', 'Conta nova da Meta')$$, 'ads_integrations_credential_invalid');

select is(public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'EAAB-fixture-token-123456', 'Conta nova da Meta')->>'last4', '3456',
  'saving returns only the last four characters');
select is((select decrypted_secret from vault.decrypted_secrets
            where name = 'eva_ads/e8900000-0000-4000-8000-000000000010/META_ADS_ACCESS_TOKEN'),
  'EAAB-fixture-token-123456', 'the value is in the Vault');
select is(public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'EAAB-fixture-token-rotated-9999', 'Token trocado na Meta')->>'last4', '9999',
  'saving again rotates the same Vault secret');
select is((select count(*)::integer from vault.secrets
            where name = 'eva_ads/e8900000-0000-4000-8000-000000000010/META_ADS_ACCESS_TOKEN'), 1,
  'rotation keeps one secret per name');

select ok(position('EAAB-fixture' in public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')::text) = 0,
  'the status never carries the value');
select is((select c->'credentials'->0->>'last4'
             from jsonb_array_elements(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->'channels') c
            where c->>'channel' = 'meta_ads'), '9999', 'the Diretoria sees the last four characters');
select is(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->>'diretoria', 'true',
  'the owner is Diretoria');

-- IDs that the sync already reads elsewhere follow the saved value; the switch stays as it was.
select is(public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'GOOGLE_ADS_CUSTOMER_ID', '123-456-7890', 'Conta do Google')->>'last4', '7890', 'the Google id is normalised');
select is((select config->>'customer_id' from private.eva_feature_flag_overrides
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and flag_key = 'eva.google_ads_sync'),
  '1234567890', 'the Google sync reads the same customer id');
select is((select enabled from private.eva_feature_flag_overrides
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and flag_key = 'eva.google_ads_sync'),
  false, 'saving the id does not switch the sync on');
select is(public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'META_ADS_AD_ACCOUNT_ID', 'act_998877', 'Conta de anúncios da Meta')->>'last4', '8877', 'the Meta account is normalised');
select is((select ad_account_ids from public.eva_meta_ads_settings where empresa_id = 'e8900000-0000-4000-8000-000000000010'),
  array['act_998877'], 'the Meta sync reads the same account');

-- Switch: reason required, unknown flag refused, config kept, audit and ledger written.
select pg_temp.expect_error($$select public.eva_ads_integration_set_flag('e8900000-0000-4000-8000-000000000010',
  'eva.google_ads_sync', true, 'ok')$$, 'ads_integrations_reason_required');
select pg_temp.expect_error($$select public.eva_ads_integration_set_flag('e8900000-0000-4000-8000-000000000010',
  'eva.patient_plan_withdrawal_period', false, 'Desligar outra coisa')$$, 'ads_integrations_unknown_flag');
select is(public.eva_ads_integration_set_flag('e8900000-0000-4000-8000-000000000010',
  'eva.google_ads_sync', true, 'Começar a ler o Google')->>'enabled', 'true', 'the Diretoria switches the sync on');
select is((select config->>'customer_id' from private.eva_feature_flag_overrides
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and flag_key = 'eva.google_ads_sync'),
  '1234567890', 'switching keeps the flag config');
select is((select reason from private.eva_feature_flag_audit
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and flag_key = 'eva.google_ads_sync'
            order by created_at desc nulls last limit 1), 'Começar a ler o Google', 'the reason is audited');
select is((select count(*)::integer from public.eva_event_ledger
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and event_type = 'ads.integration.flag.changed'
              and payload->>'flagKey' = 'eva.google_ads_sync' and payload->>'reason' = 'Começar a ler o Google'), 1,
  'the switch is in the ledger with the reason');
select ok(not exists (select 1 from public.eva_event_ledger
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and payload::text like '%EAAB-fixture%'),
  'no secret value reaches the ledger');

-- Edge side: values only for service_role; without empresa only when a single company saved it.
select pg_temp.expect_error($$select public.eva_ads_credentials_runtime('e8900000-0000-4000-8000-000000000010', array['META_ADS_ACCESS_TOKEN'])$$,
  'Service role required');
select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000010',
  'WHATSAPP_CLOUD_APP_SECRET', 'app-secret-fixture-1', 'WhatsApp oficial da Eva');
select pg_temp.act_as_service();
select is(public.eva_ads_credentials_runtime('e8900000-0000-4000-8000-000000000010', array['META_ADS_ACCESS_TOKEN'])->>'META_ADS_ACCESS_TOKEN',
  'EAAB-fixture-token-rotated-9999', 'the Edge reads the saved token of the company');
select is(public.eva_ads_credentials_runtime(null, array['WHATSAPP_CLOUD_APP_SECRET'])->>'WHATSAPP_CLOUD_APP_SECRET',
  'app-secret-fixture-1', 'the webhook reads a secret saved by a single company');
select pg_temp.act_as('e8900000-0000-4000-8000-000000000001');
select public.eva_ads_credential_save('e8900000-0000-4000-8000-000000000011',
  'WHATSAPP_CLOUD_APP_SECRET', 'app-secret-fixture-2', 'WhatsApp oficial da revenda');
select pg_temp.act_as_service();
select is(public.eva_ads_credentials_runtime(null, array['WHATSAPP_CLOUD_APP_SECRET']), '{}'::jsonb,
  'an ambiguous secret is not returned without the company (env fallback)');

-- Test result: codes and sources only, shown as last check and last error.
select is(public.eva_ads_integration_check_record('e8900000-0000-4000-8000-000000000010', 'meta_ads', 'error',
  'meta_ads_credential_rejected', '{"META_ADS_ACCESS_TOKEN":"vault","GOOGLE_ADS_CLIENT_ID":"env","META_ADS_APP_SECRET":"segredo"}',
  'e8900000-0000-4000-8000-000000000001')->>'ok', 'false', 'the Edge records a failed check');
select is((select sources from private.eva_ads_integration_checks
            where empresa_id = 'e8900000-0000-4000-8000-000000000010' and channel = 'meta_ads'),
  '{"META_ADS_ACCESS_TOKEN":"vault"}'::jsonb, 'only known names and source words are kept');
select pg_temp.act_as('e8900000-0000-4000-8000-000000000002');
select is((select c->'lastError'->>'code'
             from jsonb_array_elements(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->'channels') c
            where c->>'channel' = 'meta_ads'), 'meta_ads_credential_rejected', 'the failed check is the last error');
select is((select c->'credentials'->0->>'last4'
             from jsonb_array_elements(public.eva_ads_integrations_status('e8900000-0000-4000-8000-000000000010')->'channels') c
            where c->>'channel' = 'meta_ads'), null, 'a manager does not see the last characters');

-- Remove: the Vault secret goes away and the adapter falls back to the env var.
select pg_temp.act_as('e8900000-0000-4000-8000-000000000001');
select is(public.eva_ads_credential_remove('e8900000-0000-4000-8000-000000000010',
  'META_ADS_ACCESS_TOKEN', 'Voltar para a env do servidor')->>'removed', 'true', 'the Diretoria removes a saved value');
select is((select count(*)::integer from vault.secrets
            where name = 'eva_ads/e8900000-0000-4000-8000-000000000010/META_ADS_ACCESS_TOKEN'), 0, 'the Vault secret is gone');
select is((select count(*)::integer from public.eva_event_ledger
            where empresa_id = 'e8900000-0000-4000-8000-000000000010'
              and event_type in ('ads.integration.credential.saved', 'ads.integration.credential.removed')), 6,
  'every save and removal is in the ledger');

select * from extensions.finish();
rollback;
