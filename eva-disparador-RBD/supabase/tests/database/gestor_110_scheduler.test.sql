-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/110_scheduler.test.sql
-- L24: rotinas padrão por empresa e agendador do scheduled-jobs-worker
-- (202610190040).
--
-- Prova que:
--   * a empresa de planos (Luto) ganha a lista inteira de rotinas padrão ao ser
--     criada, pelo provisionamento ou pelo módulo ligado depois;
--   * a empresa de veículos (Celomar) não ganha nenhuma rotina de planos e
--     continua só com as rotinas de ativos;
--   * a rotina para empresas que já existem cria só o que falta e não mexe no
--     que a equipe mudou;
--   * a próxima execução segue o horário local da expressão;
--   * o agendamento pelo pg_cron não liga sozinho, não guarda o segredo no
--     comando e só o dono do banco pode chamar;
--   * o resumo de saúde só abre para service_role.
--
-- Dados fictícios. Roda como postgres.
begin;
set local timezone to 'UTC';
select plan(43);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select is_definer('gestor_private', 'ensure_default_scheduled_jobs', array['uuid'], 'ensure_default_scheduled_jobs é SECURITY DEFINER');
select is_definer('gestor_private', 'schedule_super_gestor_worker', array['text', 'text', 'text'], 'schedule_super_gestor_worker é SECURITY DEFINER');
select is_definer('gestor', 'scheduler_health_summary', array[]::name[], 'scheduler_health_summary é SECURITY DEFINER');
select is(
  (select count(*)::integer
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef
     and (n.nspname, p.proname) in (
       ('gestor_private', 'tenant_uses_plan_jobs'), ('gestor_private', 'ensure_default_scheduled_jobs'),
       ('gestor_private', 'ensure_default_scheduled_jobs_all'), ('gestor_private', 'platform_tenants_default_jobs'),
       ('gestor_private', 'module_entitlements_default_jobs'), ('gestor_private', 'schedule_super_gestor_worker'),
       ('gestor_private', 'unschedule_super_gestor_worker'), ('gestor', 'scheduler_health_summary'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path=']))::integer,
  0,
  'funções SECURITY DEFINER novas com search_path vazio'
);
select has_trigger('gestor', 'platform_tenants', 'platform_tenants_default_jobs', 'gatilho em platform_tenants');
select has_trigger('gestor', 'tenant_module_entitlements', 'tenant_module_entitlements_default_jobs', 'gatilho em tenant_module_entitlements');

-- Lista inteira: treze rotinas, todas aceitas pela lista de tipos.
select is((select count(*)::integer from gestor_private.default_scheduled_jobs()), 13, 'lista padrão tem as 13 rotinas (202609200007 + SUSPEND_BENEFITS da 202610200030 + ISSUE_PLAN_GATEWAY_CHARGES da 202610200210 + EXPIRE_STAGED_PORTFOLIO_IMPORTS da 202610200410)');
select is(
  (select string_agg(job_type, ',' order by job_type) from gestor_private.default_scheduled_jobs()),
  'CHECK_PROVIDER_HEALTH,DELIVER_EVA_OUTBOX,EMIT_DELINQUENCY_EVENTS,END_WAITING_PERIODS,EXPIRE_STAGED_PORTFOLIO_IMPORTS,GENERATE_INVOICES,ISSUE_PLAN_GATEWAY_CHARGES,MAKE_COMMISSIONS_ELIGIBLE,MARK_OVERDUE,MONITOR_DEAD_LETTERS,RECONCILE_MANUAL,RETRY_INTEGRATIONS,SUSPEND_BENEFITS',
  'lista padrão com os tipos esperados'
);
select is(
  (select count(*)::integer from gestor_private.default_scheduled_jobs() d
   where position(quote_literal(d.job_type) in (
     select pg_get_constraintdef(c.oid) from pg_constraint c
     where c.conrelid = 'gestor.scheduled_jobs'::regclass and c.conname = 'scheduled_jobs_job_type_check')) = 0
     and position(d.job_type in (
     select pg_get_constraintdef(c.oid) from pg_constraint c
     where c.conrelid = 'gestor.scheduled_jobs'::regclass and c.conname = 'scheduled_jobs_job_type_check')) = 0),
  0,
  'todo tipo da lista padrão está na check constraint'
);
select is(
  (select pg_get_constraintdef(c.oid) like '%RUN_COLLECTION_CADENCE%' and pg_get_constraintdef(c.oid) like '%EXPIRE_VEHICLE_RESERVATIONS%'
   from pg_constraint c
   where c.conrelid = 'gestor.scheduled_jobs'::regclass and c.conname = 'scheduled_jobs_job_type_check'),
  true,
  'tipos do Celomar continuam na lista'
);

-- ---------------------------------------------------------------------------
-- Próxima execução
-- ---------------------------------------------------------------------------
select is(gestor_private.scheduled_job_next_run('0 6 * * *', 'America/Sao_Paulo', '2026-10-19 12:03:20+00'),
  '2026-10-20 09:00:00+00'::timestamptz, 'diária já passada: amanhã às 06:00 de São Paulo');
select is(gestor_private.scheduled_job_next_run('0 15 * * *', 'America/Sao_Paulo', '2026-10-19 12:03:20+00'),
  '2026-10-19 18:00:00+00'::timestamptz, 'diária ainda por vir: hoje às 15:00 de São Paulo');
select is(gestor_private.scheduled_job_next_run('*/5 * * * *', 'America/Sao_Paulo', '2026-10-19 12:03:20+00'),
  '2026-10-19 12:08:20+00'::timestamptz, 'a cada 5 minutos');
select is(gestor_private.scheduled_job_next_run('0 * * * *', 'America/Sao_Paulo', '2026-10-19 12:03:20+00'),
  '2026-10-19 13:00:00+00'::timestamptz, 'de hora em hora: próxima virada');
select is(gestor_private.scheduled_job_next_run('0 2 * * *', 'Fuso/Inexistente', '2026-10-19 12:03:20+00'),
  '2026-10-20 05:00:00+00'::timestamptz, 'fuso inválido usa São Paulo');
select is(gestor_private.scheduled_job_next_run('0 2 1 * *', 'America/Sao_Paulo', '2026-10-19 12:03:20+00'),
  '2026-10-20 12:03:20+00'::timestamptz, 'expressão desconhecida: 24 horas depois');

-- ---------------------------------------------------------------------------
-- Empresa criada pelo provisionamento
-- ---------------------------------------------------------------------------
select lives_ok(
  $$select gestor_private.provision_yatta_tenant('{
    "schemaVersion": 1,
    "slug": "pgtap-110-luto",
    "organization": {"legalName": "Luto Teste 110 Ltda", "tradeName": "Luto Teste 110", "timezone": "America/Sao_Paulo"},
    "product": {"code": "YATTA_GESTOR_NEGOCIOS", "verticalTemplateCode": "FUNERAL_TELEMEDICINE_V1", "commercialProductCode": "CRUZEIRO_LIFE"},
    "units": [{"name": "Matriz", "code": "MATRIZ"}],
    "modules": ["dashboard", "funeral_assistance", "telemedicine"]
  }'::jsonb)$$,
  'provisiona a empresa de planos'
);
select lives_ok(
  $$select gestor_private.provision_yatta_tenant('{
    "schemaVersion": 1,
    "slug": "pgtap-110-celomar",
    "organization": {"legalName": "Celomar Teste 110 Ltda", "tradeName": "Celomar Teste 110", "timezone": "America/Sao_Paulo"},
    "product": {"code": "YATTA_GESTOR_NEGOCIOS", "verticalTemplateCode": "ASSET_RECEIVABLES_V1", "commercialProductCode": "YATTA_PATRIMONIO_RECEBIVEIS"},
    "units": [{"name": "Matriz", "code": "MATRIZ"}],
    "modules": ["dashboard", "assets", "vehicle_sales", "vehicle_rentals", "receivable_schedules"]
  }'::jsonb)$$,
  'provisiona a empresa de veículos'
);

create or replace function pg_temp.org(target_slug text) returns uuid language sql as $$
  select id from gestor.organizations where slug = target_slug $$;
create or replace function pg_temp.jobs(target_slug text) returns text language sql as $$
  select coalesce(string_agg(j.job_type, ',' order by j.job_type), '')
  from gestor.scheduled_jobs j where j.organization_id = pg_temp.org(target_slug) $$;

select is(pg_temp.jobs('pgtap-110-luto'),
  (select string_agg(job_type, ',' order by job_type) from gestor_private.default_scheduled_jobs()),
  'empresa de planos ganha a lista inteira de rotinas');
select is(
  (select count(*)::integer from gestor.scheduled_jobs j
   where j.organization_id = pg_temp.org('pgtap-110-luto') and j.enabled and j.timezone = 'America/Sao_Paulo'),
  13,
  'rotinas da empresa de planos ligadas e no fuso da empresa'
);
select is(
  (select to_char(timezone('America/Sao_Paulo', j.next_run_at), 'HH24:MI')
   from gestor.scheduled_jobs j
   where j.organization_id = pg_temp.org('pgtap-110-luto') and j.job_type = 'GENERATE_INVOICES'),
  '02:00',
  'primeira geração de faturas marcada para as 02:00 locais'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs j
   where j.organization_id = pg_temp.org('pgtap-110-celomar')
     and j.job_type in (select job_type from gestor_private.default_scheduled_jobs())),
  0,
  'empresa de veículos não ganha rotina de planos'
);
select ok(
  pg_temp.jobs('pgtap-110-celomar') like '%GENERATE_ASSET_RECEIVABLES%'
    and pg_temp.jobs('pgtap-110-celomar') like '%MARK_ASSET_RECEIVABLES_OVERDUE%',
  'empresa de veículos mantém as rotinas de ativos'
);

-- Reprovisionar não duplica nem muda nada.
update gestor.scheduled_jobs
set enabled = false, schedule_expression = '0 3 * * *'
where organization_id = pg_temp.org('pgtap-110-luto') and job_type = 'GENERATE_INVOICES';
select lives_ok(
  $$select gestor_private.provision_yatta_tenant('{
    "schemaVersion": 1,
    "slug": "pgtap-110-luto",
    "organization": {"legalName": "Luto Teste 110 Ltda", "tradeName": "Luto Teste 110", "timezone": "America/Sao_Paulo"},
    "product": {"code": "YATTA_GESTOR_NEGOCIOS", "verticalTemplateCode": "FUNERAL_TELEMEDICINE_V1", "commercialProductCode": "CRUZEIRO_LIFE"},
    "units": [{"name": "Matriz", "code": "MATRIZ"}],
    "modules": ["dashboard", "funeral_assistance", "telemedicine"]
  }'::jsonb)$$,
  'reprovisiona a empresa de planos'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs where organization_id = pg_temp.org('pgtap-110-luto')),
  13,
  'reprovisionar não duplica rotinas'
);
select is(
  (select enabled::text || ' ' || schedule_expression from gestor.scheduled_jobs
   where organization_id = pg_temp.org('pgtap-110-luto') and job_type = 'GENERATE_INVOICES'),
  'false 0 3 * * *',
  'rotina desligada ou alterada pela equipe fica como está'
);

-- ---------------------------------------------------------------------------
-- Módulo ligado depois e empresas que já existiam
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('11000000-0000-4000-8000-00000000000b', 'Plano Depois 110 Ltda', 'Plano Depois 110', 'pgtap-110-depois', 'America/Sao_Paulo'),
  ('11000000-0000-4000-8000-00000000000e', 'Antiga 110 Ltda', 'Antiga 110', 'pgtap-110-antiga', 'America/Sao_Paulo'),
  ('11000000-0000-4000-8000-00000000000f', 'Suspensa 110 Ltda', 'Suspensa 110', 'pgtap-110-suspensa', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('11000000-0000-4000-8000-0000000000b1', '11000000-0000-4000-8000-00000000000b', 'pgtap-110-depois', 'ACTIVE');
select is(pg_temp.jobs('pgtap-110-depois'), '', 'empresa sem módulo de planos não ganha rotina');

insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source)
values ('11000000-0000-4000-8000-0000000000b1', '11000000-0000-4000-8000-00000000000b', 'telemedicine', true, 'OVERRIDE');
select is((select count(*)::integer from gestor.scheduled_jobs where organization_id = pg_temp.org('pgtap-110-depois')),
  13, 'ligar o módulo de telemedicina cria as rotinas');

-- Empresas criadas antes desta migration (sem os gatilhos).
alter table gestor.platform_tenants disable trigger platform_tenants_default_jobs;
insert into gestor.platform_tenants (organization_id, slug, status, vertical_template_code) values
  ('11000000-0000-4000-8000-00000000000e', 'pgtap-110-antiga', 'ACTIVE', 'FUNERAL_TELEMEDICINE_V1'),
  ('11000000-0000-4000-8000-00000000000f', 'pgtap-110-suspensa', 'SUSPENDED', 'FUNERAL_TELEMEDICINE_V1');
alter table gestor.platform_tenants enable trigger platform_tenants_default_jobs;
select is(pg_temp.jobs('pgtap-110-antiga'), '', 'empresa antiga começa sem rotinas');

select ok(
  (gestor_private.ensure_default_scheduled_jobs_all()->>'jobsCreated')::integer >= 13,
  'rotina para empresas existentes cria o que falta'
);
select is((select count(*)::integer from gestor.scheduled_jobs where organization_id = pg_temp.org('pgtap-110-antiga')),
  13, 'empresa antiga ganha a lista inteira');
select is(pg_temp.jobs('pgtap-110-suspensa'), '', 'empresa suspensa não ganha rotinas');
select is(gestor_private.ensure_default_scheduled_jobs_all()->>'jobsCreated', '0', 'segunda execução não cria nada (idempotente)');
select is(gestor_private.ensure_default_scheduled_jobs(pg_temp.org('pgtap-110-celomar')), 0, 'chamada direta para o Celomar não cria nada');

-- ---------------------------------------------------------------------------
-- Agendamento pelo pg_cron (nunca ligado por migration)
-- ---------------------------------------------------------------------------
create or replace function pg_temp.super_gestor_cron_jobs() returns integer language plpgsql as $$
declare v integer := 0;
begin
  if to_regclass('cron.job') is not null then
    execute $q$select count(*)::integer from cron.job where jobname like 'super-gestor:%'$q$ into v;
  end if;
  return v;
end $$;
select is(pg_temp.super_gestor_cron_jobs(), 0, 'migration não agenda nenhum worker');

create or replace function pg_temp.error_of(q text) returns text language plpgsql as $$
begin
  execute q;
  return 'sem erro';
exception when others then
  return sqlerrm;
end $$;

-- Sem segredo no Vault (e, aqui, sem pg_cron/pg_net) a chamada para com aviso claro.
select ok(
  pg_temp.error_of($$select gestor_private.schedule_super_gestor_worker('https://abcdefghijklmnopqrst.supabase.co')$$)
    ~ '(pg_cron|pg_net) não está ligado|Vault indisponível|segredo .* não encontrado',
  'agendar sem os pré-requisitos falha com mensagem clara'
);

select lives_ok($$select vault.create_secret('valor-ficticio-pgtap-110', 'pgtap_110_outro_segredo')$$, 'segredo fictício no Vault');
select ok(
  gestor_private.scheduler_worker_http_command('https://abcdefghijklmnopqrst.supabase.co/', 'scheduled-jobs-worker')
    like '%https://abcdefghijklmnopqrst.supabase.co/functions/v1/scheduled-jobs-worker%vault.decrypted_secrets%super_gestor_internal_api_hmac_secret%',
  'comando chama o worker e lê o Bearer do Vault na hora'
);
select ok(
  position('valor-ficticio' in gestor_private.scheduler_worker_http_command('https://abcdefghijklmnopqrst.supabase.co', 'scheduled-jobs-worker')) = 0,
  'comando não carrega valor de segredo'
);
select ok(
  pg_temp.error_of($$select gestor_private.scheduler_worker_http_command('http://exemplo.test', 'scheduled-jobs-worker')$$) like '%project_url inválida%'
    and pg_temp.error_of($$select gestor_private.scheduler_worker_http_command('https://abcdefghijklmnopqrst.supabase.co', 'staff-invite')$$) like '%worker não permitido%',
  'URL sem HTTPS e função fora da lista são recusadas'
);

-- ---------------------------------------------------------------------------
-- Permissões e resumo de saúde
-- ---------------------------------------------------------------------------
select ok(
  not has_function_privilege('anon', 'gestor_private.ensure_default_scheduled_jobs_all()', 'execute')
    and not has_function_privilege('authenticated', 'gestor_private.ensure_default_scheduled_jobs(uuid)', 'execute')
    and not has_function_privilege('anon', 'gestor.scheduler_health_summary()', 'execute')
    and not has_function_privilege('authenticated', 'gestor.scheduler_health_summary()', 'execute')
    and has_function_privilege('service_role', 'gestor.scheduler_health_summary()', 'execute'),
  'rotinas e resumo de saúde fechados para anon e authenticated'
);
select ok(
  not has_function_privilege('service_role', 'gestor_private.schedule_super_gestor_worker(text, text, text)', 'execute')
    and not has_function_privilege('authenticated', 'gestor_private.schedule_super_gestor_worker(text, text, text)', 'execute')
    and not has_function_privilege('service_role', 'gestor_private.unschedule_super_gestor_worker(text)', 'execute'),
  'agendar e desagendar só pelo dono do banco'
);

update gestor.scheduled_jobs
set next_run_at = now() - interval '2 hours'
where organization_id = pg_temp.org('pgtap-110-luto') and job_type = 'MARK_OVERDUE';
select ok(
  (gestor.scheduler_health_summary()->>'scheduledJobsLate')::integer >= 1
    and (gestor.scheduler_health_summary() ?& array['failureQueue', 'deadLettersOpen', 'jobRunsFailed24h', 'scheduledJobsStuck', 'lastJobRunAt']),
  'resumo de saúde aponta rotina atrasada e traz a fila de falhas'
);

select * from finish();
rollback;
