-- Carga MobiMedical (licitação), parte 30: tempo de banco por operação.
--
-- Mede, dentro do Postgres, quanto cada chamada do portal custa com o volume
-- carregado: o mesmo papel (authenticated), a mesma sessão nativa (session_id
-- + x-eva-patient-proof) e a mesma RPC que o BFF chama pelo PostgREST. Fica
-- de fora só a rede e o PostgREST (medidos pelos testes k6).
--
--   select carga.medir(64544, 200);   -- titulares carregados, chamadas por operação
--
-- Resultado: por operação, média, p50, p95 e máximo em ms, e quantas deram
-- erro (o código do erro de exemplo vai junto).

create or replace function carga.medir(p_titulares bigint, p_n integer default 200)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_mm_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_mm uuid;
  v_op record;
  v_t bigint;
  v_v bigint;
  v_t0 timestamptz;
  v_ms double precision[];
  v_erros integer;
  v_erro text;
  v_out jsonb := '{}';
  v_cliente uuid;
  v_token text;
  v_pin jsonb;
begin
  perform carga.assert_homolog();
  select id into strict v_mm from public.eva_products where code = 'MOBIMEDICAL';
  for v_op in
    select * from (values
      ('portal.gate', 'select public.eva_patient_auth_session_gate()', 'authenticated'),
      ('portal.plan_self_context', 'select public.eva_patient_plan_self_context()', 'authenticated'),
      ('portal.plan_financial_context', 'select public.eva_patient_plan_financial_context()', 'authenticated'),
      ('portal.clinic_self_context', 'select public.eva_clinic_patient_self_context()', 'authenticated'),
      ('portal.payment_snapshot', 'select public.eva_client_payment_snapshot($1, $2)', 'authenticated'),
      ('portal.health_snapshot', 'select public.eva_client_health_snapshot($1, $2, $3)', 'authenticated'),
      ('portal.clinic_readiness', 'select public.eva_clinic_patient_readiness($1, $2, $3)', 'authenticated'),
      ('portal.terms_status', 'select public.eva_patient_terms_status()', 'authenticated'),
      ('portal.privacy_status', 'select public.eva_patient_privacy_policy_status()', 'authenticated'),
      ('portal.registration_status', 'select public.eva_patient_portal_self_registration_status()', 'authenticated'),
      ('bff.session_command', 'select public.eva_patient_auth_command(''session'', jsonb_build_object(''token_hash'', $4))', 'service_role'),
      ('bff.pin_login_command', 'select public.eva_patient_auth_command(''pin_login'', $5)', 'service_role'),
      ('planos.public_catalog', 'select public.eva_patient_public_plan_catalog()', 'service_role')
    ) as o(nome, sql, papel)
  loop
    v_ms := '{}';
    v_erros := 0;
    v_erro := null;
    for i in 1..p_n loop
      v_t := 1 + floor(random() * p_titulares)::bigint;
      v_v := v_t * 4;
      -- Argumentos antes de trocar de papel: o authenticated não enxerga o schema carga.
      v_cliente := carga.id(1, v_v);
      v_token := encode(extensions.digest('carga-device-' || v_v, 'sha256'), 'hex');
      v_pin := jsonb_build_object('identifier', carga.cpf(v_v),
        'identifier_hash', encode(extensions.digest('carga-id-' || v_v, 'sha256'), 'hex'),
        'ip_hash', encode(extensions.digest('carga-ip-' || i, 'sha256'), 'hex'), 'ip_known', true,
        'browser_hash', encode(extensions.digest('carga-browser-' || v_v, 'sha256'), 'hex'),
        'pin_secret', encode(extensions.digest('carga-pin', 'sha256'), 'hex'), 'upgrade_allowed', true);
      perform set_config('request.jwt.claims', case when v_op.papel = 'service_role' then '{"role":"service_role"}'
        else jsonb_build_object('sub', carga.id(2, v_v), 'role', 'authenticated', 'session_id', carga.id(17, v_v))::text end, true);
      perform set_config('request.jwt.claim.sub', case when v_op.papel = 'service_role' then '' else carga.id(2, v_v)::text end, true);
      perform set_config('request.jwt.claim.role', v_op.papel, true);
      perform set_config('request.headers', jsonb_build_object('x-eva-patient-proof', carga.prova(v_v))::text, true);
      perform set_config('role', v_op.papel, true);
      v_t0 := clock_timestamp();
      begin
        execute v_op.sql using v_mm_empresa, v_mm, v_cliente, v_token, v_pin;
      exception when others then
        v_erros := v_erros + 1;
        v_erro := coalesce(v_erro, left(sqlerrm, 80));
      end;
      v_ms := v_ms || extract(epoch from clock_timestamp() - v_t0) * 1000;
      perform set_config('role', 'postgres', true);
    end loop;
    v_out := v_out || jsonb_build_object(v_op.nome, jsonb_strip_nulls(jsonb_build_object(
      'media', round((select avg(x) from unnest(v_ms) x)::numeric, 2),
      'p50', round((select percentile_cont(0.5) within group (order by x) from unnest(v_ms) x)::numeric, 2),
      'p95', round((select percentile_cont(0.95) within group (order by x) from unnest(v_ms) x)::numeric, 2),
      'max', round((select max(x) from unnest(v_ms) x)::numeric, 2),
      'erros', v_erros, 'erro', v_erro)));
  end loop;
  return v_out;
end;
$$;

revoke all on function carga.medir(bigint, integer) from public, anon, authenticated, service_role;

-- Webhook do Asaas: recebe p_n pagamentos de faturas em aberto da carga
-- (o que a Edge asaas-webhook grava) e processa a caixa em lotes de 25 (o que
-- o asaas-payment-inbox-worker faz). Devolve ms por evento em cada etapa.
-- Grava de verdade: as faturas escolhidas ficam pagas.
create or replace function carga.medir_webhook(p_n integer default 200)
returns jsonb
language plpgsql
set search_path = ''
set statement_timeout = '0'
as $$
declare
  v_mm_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_ev jsonb[];
  v_e jsonb;
  v_t0 timestamptz;
  v_ms double precision[] := '{}';
  v_proc jsonb;
  v_total_proc double precision := 0;
  v_processados bigint := 0;
  v_erros integer := 0;
  v_erro text;
begin
  perform carga.assert_homolog();
  select array_agg(jsonb_build_object(
           'eventId', 'evt_carga_wh_' || substr(i.id::text, 25), 'eventType', 'PAYMENT_RECEIVED',
           'paymentId', i.external_charge_id, 'paymentStatus', 'RECEIVED',
           'grossAmountCents', i.amount_cents, 'netAmountCents', i.amount_cents,
           'externalReference', 'eva_sale:' || i.contract_id || ':' || i.id,
           'paymentDate', current_date::text, 'category', 'RECEIVED'))
    into v_ev
  from (select * from public.eva_finance_installments
        where id::text like 'c4a00005-%' and status = 'pending' and external_charge_id like 'pay_carga_%'
        order by id limit p_n) i;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('role', 'service_role', true);
  foreach v_e in array coalesce(v_ev, '{}') loop
    v_t0 := clock_timestamp();
    begin
      perform public.eva_finance_asaas_event_receive(v_mm_empresa, 'homolog-asaas-sandbox', v_e);
    exception when others then
      v_erros := v_erros + 1;
      v_erro := coalesce(v_erro, left(sqlerrm, 80));
    end;
    v_ms := v_ms || extract(epoch from clock_timestamp() - v_t0) * 1000;
  end loop;
  loop
    v_t0 := clock_timestamp();
    v_proc := public.eva_finance_asaas_payment_inbox_process(25);
    v_total_proc := v_total_proc + extract(epoch from clock_timestamp() - v_t0) * 1000;
    v_processados := v_processados + coalesce((v_proc ->> 'claimed')::bigint, 0);
    exit when coalesce((v_proc ->> 'claimed')::integer, 0) = 0;
  end loop;
  perform set_config('role', 'postgres', true);
  return jsonb_strip_nulls(jsonb_build_object(
    'eventos', coalesce(array_length(v_ev, 1), 0),
    'receber_media_ms', round((select avg(x) from unnest(v_ms) x)::numeric, 2),
    'receber_p95_ms', round((select percentile_cont(0.95) within group (order by x) from unnest(v_ms) x)::numeric, 2),
    'processar_ms_por_evento', round((v_total_proc / greatest(v_processados, 1))::numeric, 2),
    'processados', v_processados, 'ultimo_lote', v_proc, 'erros', v_erros, 'erro', v_erro));
end;
$$;

revoke all on function carga.medir_webhook(integer) from public, anon, authenticated, service_role;

-- Compra pelo portal (o que a Edge eva-patient-plan-checkout faz no banco):
-- cria p_n pacientes novos sem plano (vidas 9.000.000 + p_base + i) e mede
-- prepare (paciente), claim+context e finish (serviço, com a resposta do
-- Asaas simulada). Rode dentro de uma transação que você desfaz:
--   do $$ begin raise exception '%', carga.medir_compra(30, 0); end $$;
create or replace function carga.medir_compra(p_n integer default 30, p_base bigint default 0)
returns jsonb
language plpgsql
set search_path = ''
set statement_timeout = '0'
as $$
declare
  e constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  mm uuid; u uuid; l uuid; v bigint; prep jsonb; claim jsonb; ctx jsonb; t0 timestamptz; tv record;
  tp double precision[] := '{}'; tc double precision[] := '{}'; tf double precision[] := '{}';
  erros integer := 0; erro text;
begin
  perform carga.assert_homolog();
  select id into strict mm from public.eva_products where code = 'MOBIMEDICAL';
  select version_id, content_sha256 into tv from private.eva_patient_terms_versions order by created_at desc limit 1;
  for i in 1..p_n loop
    v := 9000000 + p_base + i; u := carga.id(2, v); l := carga.id(1, v);
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, phone, phone_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
    values ('00000000-0000-0000-0000-000000000000', u, 'authenticated', 'authenticated', 'carga' || v || '@eva-homolog.test', '',
      now(), carga.fone(v), now(), '{}', '{}', now(), now(), '', '', '', '');
    insert into public.profiles (id, name, email, active) values (u, 'Novo ' || v, 'carga' || v || '@eva-homolog.test', true)
    on conflict (id) do nothing;
    insert into public.user_roles (user_id, role) values (u, 'client') on conflict do nothing;
    insert into public.eva_identity_profiles (user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source)
    values (u, 'Novo ' || v, 'carga' || v || '@eva-homolog.test', carga.fone(v), carga.cpf(v), 'client', 'active', 'carga-licitacao')
    on conflict (user_id) do nothing;
    insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status, routed_product_id)
    values (l, e, 'e7a00010-0000-4000-8000-000000000001', 'e7a00011-0000-4000-8000-000000000004', 'Novo ' || v, carga.fone(v), 'converted', mm);
    insert into public.eva_client_auth_links (empresa_id, client_id, user_id, status) values (e, l, u, 'ACTIVE');
    insert into private.eva_patient_terms_acceptances (user_id, version_id, content_sha256) values (u, tv.version_id, tv.content_sha256);
    begin
      perform set_config('request.jwt.claim.sub', u::text, true);
      perform set_config('request.jwt.claim.role', 'authenticated', true);
      perform set_config('request.jwt.claims', jsonb_build_object('sub', u, 'role', 'authenticated')::text, true);
      t0 := clock_timestamp();
      prep := public.eva_patient_plan_prepare(jsonb_build_object('plan_code', 'INDIVIDUAL', 'dependent_cpfs', '[]'::jsonb,
        'idempotency_key', gen_random_uuid()));
      tp := tp || extract(epoch from clock_timestamp() - t0) * 1000;
      perform set_config('request.jwt.claim.role', 'service_role', true);
      perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
      t0 := clock_timestamp();
      claim := public.eva_patient_plan_checkout_command(u, 'claim', prep);
      ctx := public.eva_patient_plan_checkout_command(u, 'context', jsonb_build_object('intentId', claim ->> 'intentId'));
      tc := tc || extract(epoch from clock_timestamp() - t0) * 1000;
      t0 := clock_timestamp();
      perform public.eva_patient_plan_checkout_command(u, 'finish', jsonb_build_object('intentId', claim ->> 'intentId',
        'accountRef', 'homolog-asaas-sandbox', 'providerCustomerId', 'cus_cg_' || v, 'providerPaymentId', 'pay_cg_' || v,
        'paymentUrl', 'https://www.asaas.com/i/pay_cg_' || v, 'amountCents', 3990, 'currency', 'BRL',
        'externalReference', ctx ->> 'externalReference'));
      tf := tf || extract(epoch from clock_timestamp() - t0) * 1000;
    exception when others then
      erros := erros + 1;
      erro := coalesce(erro, left(sqlerrm, 120));
    end;
  end loop;
  return jsonb_strip_nulls(jsonb_build_object(
    'prepare_p50_ms', (select round(percentile_cont(0.5) within group (order by x)::numeric, 1) from unnest(tp) x),
    'claim_context_p50_ms', (select round(percentile_cont(0.5) within group (order by x)::numeric, 1) from unnest(tc) x),
    'finish_p50_ms', (select round(percentile_cont(0.5) within group (order by x)::numeric, 1) from unnest(tf) x),
    'erros', erros, 'erro', erro));
end;
$$;

revoke all on function carga.medir_compra(integer, bigint) from public, anon, authenticated, service_role;
