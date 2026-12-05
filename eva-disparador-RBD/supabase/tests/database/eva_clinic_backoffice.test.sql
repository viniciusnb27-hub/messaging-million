-- Clínica na EVA (backoffice da Diretoria, só leitura): gate, formas, limite, CPF mascarado e
-- ausência de dado sensível nas RPCs eva_clinic_backoffice_* (20261106171000).
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create or replace function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

create or replace function pg_temp.expect_forbidden(p_sql text) returns void
language plpgsql as $$
declare
  v_message text;
  v_state text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text, v_state = returned_sqlstate;
    if v_state is distinct from '42501' or v_message is distinct from 'CLINIC-BACKOFFICE-403' then
      raise exception 'ASSERTION FAILED: expected 42501, got % "%" for: %', v_state, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected 42501 but the statement succeeded: %', p_sql;
end;
$$;

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

create or replace function pg_temp.keys(p jsonb) returns text[]
language sql as $$
  select coalesce(array_agg(k order by k collate "C"), '{}') from jsonb_object_keys(p) k;
$$;

-- Nenhuma chave sensível e nenhum valor sensível da fixture em lugar nenhum do retorno.
create or replace function pg_temp.clean(p jsonb) returns boolean
language sql as $$
  select p::text !~* '"(cpf|cpf_digits|cpf_sha256|document|phone|telefone|contact_number|email|primary_email|evidence|safe_error|notes|diagnosis|diagnostico|cid|queixa|conduta|prontuario|requested_doctor|doctor|magic_link|consultation_code|provider_reference|provider_patient_id)"'
    and position('11144477735' in p::text) = 0
    and position('5511999990000' in p::text) = 0
    and position('Sigilosa' in p::text) = 0
    and position('sensivel' in p::text) = 0;
$$;

-- Equipe: Diretoria A, Diretoria B, vendedor em A, paciente, c_level sem empresa.
insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('cb000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'cb-diretoria-a@example.test', now(), now()),
  ('cb000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'cb-diretoria-b@example.test', now(), now()),
  ('cb000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'cb-vendedor@example.test', now(), now()),
  ('cb000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'cb-paciente@example.test', now(), now()),
  ('cb000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'cb-sem-empresa@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('cb000000-0000-4000-8000-000000000001', 'Diretoria A', true),
  ('cb000000-0000-4000-8000-000000000002', 'Diretoria B', true),
  ('cb000000-0000-4000-8000-000000000003', 'Vendedor', true),
  ('cb000000-0000-4000-8000-000000000004', 'Paciente', true),
  ('cb000000-0000-4000-8000-000000000005', 'Sem empresa', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('cb000000-0000-4000-8000-000000000001', 'c_level'),
  ('cb000000-0000-4000-8000-000000000002', 'c_level'),
  ('cb000000-0000-4000-8000-000000000003', 'seller'),
  ('cb000000-0000-4000-8000-000000000005', 'c_level')
on conflict do nothing;
insert into public.eva_identity_profiles (user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source) values
  ('cb000000-0000-4000-8000-000000000004', 'Paciente', 'cb-paciente@example.test', null, '11144477735', 'client', 'active', 'supabase');

insert into public.crm_empresas (id, name, slug, active) values
  ('cb100000-0000-4000-8000-000000000001', 'Clínica A', 'cb-clinica-a', true),
  ('cb100000-0000-4000-8000-000000000002', 'Clínica B', 'cb-clinica-b', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('cb100000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000001', 'admin', true),
  ('cb100000-0000-4000-8000-000000000002', 'cb000000-0000-4000-8000-000000000002', 'admin', true),
  ('cb100000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000003', 'admin', true);

insert into public.eva_products (code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active', sales_enabled = true, billing_enabled = true;
select set_config('test.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);

insert into public.pipelines (id, name, owner_id, empresa_id) values
  ('cb200000-0000-4000-8000-000000000001', 'Clínica sintética', 'cb000000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages (id, pipeline_id, name, empresa_id) values
  ('cb300000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'Sintética', 'cb100000-0000-4000-8000-000000000001');
insert into public.agents (id, user_id, empresa_id, name, type, status, crm_enabled, crm_pipeline_id, crm_default_stage_id) values
  ('cb400000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001',
   'Agente sintético', 'receptive', 'active', true, 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001');
-- Só a empresa A tem a clínica configurada.
insert into public.eva_clinic_product_config (empresa_id, product_id, provider_key, default_agent_id, base_url, enabled, effect_mode, metadata) values
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'MOBIMEDICAL',
   'cb400000-0000-4000-8000-000000000001', 'https://clinic.invalid', true, 'ACTIVE', '{}');

-- Pacientes: Ana (com CPF), Bruno, um lead cujo nome é o telefone e 205 extras.
-- Fora da base: um arquivado e um lead sem vínculo com a clínica.
insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status) values
  ('cb610000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001', 'Ana Clinica', '5511999990001', 'active'),
  ('cb610000-0000-4000-8000-000000000002', 'cb100000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001', 'Bruno Clinica', '5511999990002', 'active'),
  ('cb610000-0000-4000-8000-000000000003', 'cb100000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001', '5511999990000', '5511999990000', 'active'),
  ('cb610000-0000-4000-8000-000000000004', 'cb100000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001', 'Arquivado Clinica', '5511999990004', 'archived'),
  ('cb610000-0000-4000-8000-000000000005', 'cb100000-0000-4000-8000-000000000001', 'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001', 'Lead Solto', '5511999990005', 'active');
insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status)
select ('cb600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'cb100000-0000-4000-8000-000000000001',
       'cb200000-0000-4000-8000-000000000001', 'cb300000-0000-4000-8000-000000000001',
       'Extra ' || lpad(n::text, 3, '0'), '55118' || lpad(n::text, 8, '0'), 'active'
from generate_series(1, 205) n;

insert into public.eva_clinic_provider_bindings (empresa_id, product_id, client_id, provider_key, provider_client_ref_hash, metadata)
select l.empresa_id, current_setting('test.product')::uuid, l.id, 'MOBIMEDICAL', repeat(substr(md5(l.id::text), 1, 8), 8), '{}'::jsonb
from public.crm_leads l
where l.empresa_id = 'cb100000-0000-4000-8000-000000000001' and l.id <> 'cb610000-0000-4000-8000-000000000005';

insert into public.eva_client_auth_links (empresa_id, client_id, user_id, status) values
  ('cb100000-0000-4000-8000-000000000001', 'cb610000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000004', 'ACTIVE');

-- Pendências. Entram: bloqueio com cliente, reembolso com valor, telefone inválido (o mais antigo
-- dos médios, com evidência sensível) e 205 extras. Ficam fora: resolvida, código que não é da
-- Clínica, reembolso de contrato que não é de plano de paciente, e a pendência da empresa B.
insert into public.eva_data_quality_issues (empresa_id, product_id, entity_type, entity_id, issue_code, severity, status, evidence, detected_at) values
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'clinic.financial_sync', 'cb700000-0000-4000-8000-000000000001',
   'lsx_suspension_forbidden', 'BLOCKING', 'OPEN', '{"clientId": "cb610000-0000-4000-8000-000000000001", "providerPatientId": "901"}', now() - interval '1 hour'),
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'patient.clinic.session_ledger', 'cb700000-0000-4000-8000-000000000002',
   'clinic_session_refund_required', 'ERROR', 'ACKNOWLEDGED', '{"amountCents": 5000, "reason": "unscheduled_credit_refund"}', now() - interval '1 hour'),
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'crm_lead', 'cb610000-0000-4000-8000-000000000003',
   'lsx_phone_invalid', 'WARNING', 'OPEN', '{"phone": "5511999990000", "cpf": "11144477735"}', now() - interval '2 days'),
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'crm_lead', 'cb610000-0000-4000-8000-000000000002',
   'lsx_phone_invalid', 'WARNING', 'RESOLVED', '{}', now()),
  ('cb100000-0000-4000-8000-000000000001', null, 'finance.postpaid_invoice_issue', 'cb700000-0000-4000-8000-000000000003',
   'postpaid_invoice_issue_failed', 'ERROR', 'OPEN', '{}', now()),
  ('cb100000-0000-4000-8000-000000000001', null, 'finance.contract_cancellation', 'cb700000-0000-4000-8000-000000000004',
   'withdrawal_refund_required', 'ERROR', 'OPEN', '{"contractId": "cb700000-0000-4000-8000-000000000005"}', now()),
  ('cb100000-0000-4000-8000-000000000002', null, 'crm_lead', 'cb700000-0000-4000-8000-000000000006',
   'lsx_phone_invalid', 'WARNING', 'OPEN', '{}', now());
insert into public.eva_data_quality_issues (empresa_id, product_id, entity_type, entity_id, issue_code, severity, evidence)
select 'cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'crm_lead',
       ('cb600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'lsx_email_invalid', 'WARNING', '{}'
from generate_series(1, 205) n;

-- LSX: uma rodada aplicada e um cadastro duplicado (conta como pendência média).
insert into private.eva_clinic_lsx_import_runs (id, empresa_id, product_id, mode, status, counters, finished_at) values
  ('cb800000-0000-4000-8000-000000000001', 'cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
   'APPLY', 'COMPLETED', '{"conflictCodes": {}, "skipCodes": {}, "ERROR": 1, "CONFLICT": 2}', now());
insert into private.eva_clinic_lsx_import_patients (empresa_id, product_id, provider_patient_id, cpf_sha256, status, conflict_code, snapshot_sha256, first_run_id, last_run_id) values
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, '901', repeat('a', 64), 'CONFLICT',
   'cpf_on_two_provider_patients', repeat('b', 64), 'cb800000-0000-4000-8000-000000000001', 'cb800000-0000-4000-8000-000000000001');

-- Atendimentos: 205 pedidos com nome de especialidade, um com código da LSX e dado sensível, e um PA.
insert into public.eva_clinic_appointment_requests (empresa_id, product_id, beneficiary_client_id, requested_specialty, requested_date, requested_time, logical_key, idempotency_key)
select 'cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'cb610000-0000-4000-8000-000000000002', 'Cardiologia',
       (now() at time zone 'America/Sao_Paulo')::date + 3, '10:00', 'cb-backoffice-' || n, 'cb-backoffice-' || n
from generate_series(1, 205) n;
insert into public.eva_clinic_appointment_requests (empresa_id, product_id, beneficiary_client_id, requested_specialty, requested_date, requested_time, requested_doctor, safe_error, logical_key, idempotency_key) values
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'cb610000-0000-4000-8000-000000000002', '8',
   (now() at time zone 'America/Sao_Paulo')::date + 3, 'sem horario', 'Dra Sigilosa', 'erro sensivel', 'cb-backoffice-codigo', 'cb-backoffice-codigo');
insert into private.eva_clinic_emergency_sessions (empresa_id, product_id, beneficiary_client_id, actor_user_id, idempotency_key, status, access_kind) values
  ('cb100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'cb610000-0000-4000-8000-000000000001',
   'cb000000-0000-4000-8000-000000000004', 'cb900000-0000-4000-8000-000000000001', 'UNKNOWN', 'PAID');

do $$
declare
  v_a constant uuid := 'cb100000-0000-4000-8000-000000000001';
  v_b constant uuid := 'cb100000-0000-4000-8000-000000000002';
  v_ana constant uuid := 'cb610000-0000-4000-8000-000000000001';
  v_call text;
  v_pend jsonb;
  v_pats jsonb;
  v_cons jsonb;
  v_lsx jsonb;
  v_item jsonb;
begin
  -- Contrato das funções.
  perform pg_temp.ok((select d.enabled = false from private.eva_feature_flag_defaults d
    where d.flag_key = 'eva.clinic_backoffice'), 'flag nasce OFF');
  perform pg_temp.ok((select bool_and(p.prosecdef and p.provolatile = 's' and 'search_path=""' = any(p.proconfig))
    from pg_proc p where p.oid in (
      'public.eva_clinic_backoffice_pendencies(uuid,integer)'::regprocedure,
      'public.eva_clinic_backoffice_patients(uuid,text,text,integer,integer)'::regprocedure,
      'public.eva_clinic_backoffice_consultations(uuid,text,integer,integer,integer)'::regprocedure,
      'public.eva_clinic_backoffice_lsx_health(uuid)'::regprocedure)), 'RPCs: definer, stable, search_path vazio');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.eva_clinic_backoffice_pendencies(uuid,integer)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_clinic_backoffice_patients(uuid,text,text,integer,integer)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_clinic_backoffice_consultations(uuid,text,integer,integer,integer)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_clinic_backoffice_lsx_health(uuid)', 'execute'),
    'authenticated chama as RPCs');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_clinic_backoffice_pendencies(uuid,integer)', 'execute')
    and not has_function_privilege('anon', 'public.eva_clinic_backoffice_patients(uuid,text,text,integer,integer)', 'execute')
    and not has_function_privilege('anon', 'public.eva_clinic_backoffice_consultations(uuid,text,integer,integer,integer)', 'execute')
    and not has_function_privilege('anon', 'public.eva_clinic_backoffice_lsx_health(uuid)', 'execute'),
    'anon não chama as RPCs');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'private.eva_clinic_backoffice_require(uuid)', 'execute')
    and not has_function_privilege('authenticated', 'private.eva_clinic_backoffice_cpf_digits(uuid,uuid)', 'execute'),
    'apoios sem EXECUTE para a API');

  execute 'set local role authenticated';

  -- Sem papel, sem sessão, outra empresa: 42501 nas quatro RPCs.
  foreach v_call in array array[
    format('select public.eva_clinic_backoffice_pendencies(%L)', v_a),
    format('select public.eva_clinic_backoffice_patients(%L)', v_a),
    format('select public.eva_clinic_backoffice_consultations(%L)', v_a),
    format('select public.eva_clinic_backoffice_lsx_health(%L)', v_a)
  ] loop
    perform pg_temp.as_user(null);
    perform pg_temp.expect_forbidden(v_call);
    perform pg_temp.as_user('cb000000-0000-4000-8000-000000000003'); -- vendedor da empresa
    perform pg_temp.expect_forbidden(v_call);
    perform pg_temp.as_user('cb000000-0000-4000-8000-000000000004'); -- paciente
    perform pg_temp.expect_forbidden(v_call);
    perform pg_temp.as_user('cb000000-0000-4000-8000-000000000005'); -- c_level sem empresa
    perform pg_temp.expect_forbidden(v_call);
    perform pg_temp.as_user('cb000000-0000-4000-8000-000000000002'); -- Diretoria de outra empresa
    perform pg_temp.expect_forbidden(v_call);
  end loop;
  perform pg_temp.as_user('cb000000-0000-4000-8000-000000000001');
  perform pg_temp.expect_forbidden('select public.eva_clinic_backoffice_pendencies(null)');
  perform pg_temp.expect_forbidden(format('select public.eva_clinic_backoffice_lsx_health(%L)', v_b));

  -- A Diretoria de B lê só a própria empresa.
  perform pg_temp.as_user('cb000000-0000-4000-8000-000000000002');
  perform pg_temp.ok((public.eva_clinic_backoffice_pendencies(v_b) ->> 'total')::int = 1, 'B: só a própria pendência');
  perform pg_temp.ok((public.eva_clinic_backoffice_patients(v_b) ->> 'total')::int = 0, 'B: sem clínica, sem paciente');
  perform pg_temp.ok((public.eva_clinic_backoffice_consultations(v_b) ->> 'total')::int = 0, 'B: sem atendimento');

  perform pg_temp.as_user('cb000000-0000-4000-8000-000000000001');

  -- Pendências.
  v_pend := public.eva_clinic_backoffice_pendencies(v_a, 1000);
  perform pg_temp.ok(pg_temp.keys(v_pend) = array['by_severity', 'generated_at', 'items', 'total'], 'pendências: chaves');
  perform pg_temp.ok((v_pend ->> 'total')::int = 209, 'pendências: total sem resolvida, outro código, outro contrato ou outra empresa');
  perform pg_temp.ok(v_pend -> 'by_severity' = '{"critical": 1, "high": 1, "medium": 207}'::jsonb, 'pendências: por severidade');
  perform pg_temp.ok(jsonb_array_length(v_pend -> 'items') = 200, 'pendências: limite 200');
  perform pg_temp.ok(jsonb_array_length(public.eva_clinic_backoffice_pendencies(v_a) -> 'items') = 100, 'pendências: padrão 100');
  perform pg_temp.ok(pg_temp.clean(v_pend), 'pendências: sem dado sensível');
  v_item := v_pend -> 'items' -> 0;
  perform pg_temp.ok(pg_temp.keys(v_item) = array['action_href', 'age_hours', 'amount_cents', 'client_id', 'client_label',
    'code', 'id', 'opened_at', 'severity', 'title'], 'pendência: chaves');
  perform pg_temp.ok(v_item ->> 'severity' = 'critical' and (v_item ->> 'client_id')::uuid = v_ana
    and v_item ->> 'client_label' = 'Ana Clinica' and v_item ->> 'action_href' = '/clinica/lsx'
    and v_item ->> 'title' !~ '_', 'pendência: bloqueio primeiro, com cliente e título de negócio');
  v_item := v_pend -> 'items' -> 1;
  perform pg_temp.ok(v_item ->> 'severity' = 'high' and (v_item ->> 'amount_cents')::bigint = 5000
    and v_item -> 'client_id' = 'null'::jsonb, 'pendência: valor sai da evidência; cliente desconhecido fica null');
  v_item := v_pend -> 'items' -> 2;
  perform pg_temp.ok(v_item ->> 'code' = 'lsx_phone_invalid' and v_item ->> 'client_label' = 'Paciente'
    and (v_item ->> 'age_hours')::int >= 47
    and v_item ->> 'action_href' = '/crm/clientes/cb610000-0000-4000-8000-000000000003',
    'pendência: médio mais antigo primeiro, nome-telefone oculto, atalho para a ficha');

  -- Pacientes.
  v_pats := public.eva_clinic_backoffice_patients(v_a, null, null, 1000, 0);
  perform pg_temp.ok(pg_temp.keys(v_pats) = array['counts', 'generated_at', 'items', 'total'], 'pacientes: chaves');
  perform pg_temp.ok((v_pats ->> 'total')::int = 208, 'pacientes: sem arquivado e sem lead solto');
  perform pg_temp.ok(jsonb_array_length(v_pats -> 'items') = 200, 'pacientes: limite 200');
  perform pg_temp.ok(v_pats -> 'counts' = '{"OPORTUNIDADE": 208}'::jsonb, 'pacientes: counts do status único');
  perform pg_temp.ok(pg_temp.clean(v_pats), 'pacientes: sem dado sensível');
  perform pg_temp.ok(pg_temp.keys(v_pats -> 'items' -> 0) = array['client_id', 'cpf_masked', 'dependents_count', 'holder_client_id',
    'last_consultation_at', 'lsx_linked', 'name', 'paid_until', 'plan_label', 'role', 'status'], 'paciente: chaves');
  perform pg_temp.ok(jsonb_array_length(public.eva_clinic_backoffice_patients(v_a, null, null, 200, 200) -> 'items') = 8, 'pacientes: página final');
  perform pg_temp.ok(jsonb_array_length(public.eva_clinic_backoffice_patients(v_a, null, null, 0, 0) -> 'items') = 1, 'pacientes: limite mínimo 1');

  v_pats := public.eva_clinic_backoffice_patients(v_a, '111.444.777-35');
  perform pg_temp.ok((v_pats ->> 'total')::int = 1, 'pacientes: busca por CPF exato');
  v_item := v_pats -> 'items' -> 0;
  perform pg_temp.ok(v_item ->> 'cpf_masked' = '***.***.***-35' and v_item ->> 'name' = 'Ana Clinica'
    and v_item ->> 'status' = 'OPORTUNIDADE' and (v_item ->> 'lsx_linked')::boolean
    and (v_item ->> 'dependents_count')::int = 0 and v_item -> 'plan_label' = 'null'::jsonb
    and v_item -> 'paid_until' = 'null'::jsonb and v_item -> 'role' = 'null'::jsonb, 'paciente: CPF mascarado e campo sem fonte null');
  perform pg_temp.ok(pg_temp.clean(v_pats), 'paciente: CPF completo não sai');

  perform pg_temp.ok((public.eva_clinic_backoffice_patients(v_a, 'bruno clin') ->> 'total')::int = 1, 'pacientes: busca por nome');
  perform pg_temp.ok((public.eva_clinic_backoffice_patients(v_a, '%') ->> 'total')::int = 0, 'pacientes: curinga escapado');
  v_pats := public.eva_clinic_backoffice_patients(v_a, '5511999990000');
  perform pg_temp.ok(v_pats -> 'items' -> 0 ->> 'name' = 'Paciente' and pg_temp.clean(v_pats), 'paciente: nome-telefone oculto');

  v_pats := public.eva_clinic_backoffice_patients(v_a, null, 'oportunidade', 10, 0);
  perform pg_temp.ok((v_pats ->> 'total')::int = 208 and jsonb_array_length(v_pats -> 'items') = 10, 'pacientes: filtro de status');
  v_pats := public.eva_clinic_backoffice_patients(v_a, null, 'PAGANTE');
  perform pg_temp.ok((v_pats ->> 'total')::int = 0 and v_pats -> 'items' = '[]'::jsonb
    and v_pats -> 'counts' = '{"OPORTUNIDADE": 208}'::jsonb, 'pacientes: filtro vazio mantém counts');

  -- Consultas.
  v_cons := public.eva_clinic_backoffice_consultations(v_a, null, 30, 1000, 0);
  perform pg_temp.ok(pg_temp.keys(v_cons) = array['generated_at', 'items', 'summary', 'total'], 'consultas: chaves');
  perform pg_temp.ok((v_cons ->> 'total')::int = 207, 'consultas: total');
  perform pg_temp.ok(jsonb_array_length(v_cons -> 'items') = 200, 'consultas: limite 200');
  perform pg_temp.ok(v_cons -> 'summary' = '{"requested": 206, "confirmed": 0, "cancelled": 0, "unknown": 1, "failed": 0}'::jsonb, 'consultas: resumo');
  perform pg_temp.ok(pg_temp.clean(v_cons), 'consultas: sem dado sensível');
  perform pg_temp.ok(pg_temp.keys(v_cons -> 'items' -> 0) = array['client_id', 'client_label', 'created_at', 'id', 'kind',
    'scheduled_for', 'specialty', 'status'], 'consulta: chaves');

  v_cons := public.eva_clinic_backoffice_consultations(v_a, 'unknown');
  perform pg_temp.ok((v_cons ->> 'total')::int = 1 and (v_cons -> 'summary' ->> 'requested')::int = 206, 'consultas: filtro não muda o resumo');
  v_item := v_cons -> 'items' -> 0;
  perform pg_temp.ok(v_item ->> 'kind' = 'PA' and v_item ->> 'client_label' = 'Ana Clinica'
    and v_item -> 'specialty' = 'null'::jsonb and v_item -> 'scheduled_for' = 'null'::jsonb, 'consulta: PA');

  v_cons := public.eva_clinic_backoffice_consultations(v_a, 'requested', 30, 200, 200);
  perform pg_temp.ok(jsonb_array_length(v_cons -> 'items') = 6, 'consultas: página final');
  perform pg_temp.ok((select count(*) = 1 from jsonb_array_elements(
      public.eva_clinic_backoffice_consultations(v_a, 'requested', 30, 200, 0) -> 'items'
      || (v_cons -> 'items')) x
    where x.value -> 'specialty' = 'null'::jsonb and x.value -> 'scheduled_for' = 'null'::jsonb
      and x.value ->> 'kind' = 'AGENDADA'), 'consulta: código da LSX e horário inválido viram null');

  -- Saúde da LSX.
  v_lsx := public.eva_clinic_backoffice_lsx_health(v_a);
  perform pg_temp.ok(pg_temp.keys(v_lsx) = array['cadastro', 'courtesy', 'duplicates', 'financial_syncs', 'generated_at',
    'import', 'last_webhook_at', 'profile_mirror'], 'LSX: chaves');
  perform pg_temp.ok(v_lsx -> 'import' ->> 'status' = 'COMPLETED' and (v_lsx -> 'import' ->> 'imported')::int = 0
    and (v_lsx -> 'import' ->> 'failed')::int = 3 and v_lsx -> 'import' -> 'pending' = 'null'::jsonb, 'LSX: última rodada');
  perform pg_temp.ok((v_lsx ->> 'duplicates')::int = 1, 'LSX: duplicados');
  perform pg_temp.ok(v_lsx -> 'profile_mirror' = '{"pending": 0, "failed": 0}'::jsonb
    and v_lsx -> 'cadastro' = '{"pending": 0, "failed": 0}'::jsonb
    and v_lsx -> 'courtesy' = '{"pending": 0, "failed": 0}'::jsonb
    and v_lsx -> 'financial_syncs' = '{"unknown": 0, "oldest_unknown_at": null}'::jsonb
    and v_lsx -> 'last_webhook_at' = 'null'::jsonb, 'LSX: filas vazias');
  perform pg_temp.ok(pg_temp.clean(v_lsx), 'LSX: sem dado sensível');

  execute 'reset role';
  perform pg_temp.as_user(null);
end;
$$;

select pass('Clínica na EVA: gate, formas, limite 200, CPF mascarado e sem dado sensível');
select * from finish();
rollback;
