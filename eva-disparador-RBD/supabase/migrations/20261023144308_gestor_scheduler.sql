-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190040_scheduler.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Frente L24: rotinas padrão (robôs diários) por empresa, agendador do
-- scheduled-jobs-worker e resumo para o alerta de saúde.
--
-- Problema: a 202609200007 criava as rotinas só para a organização
-- 'luto-cruzeiro-demo' e roda antes de qualquer empresa existir. Num banco
-- novo nenhuma empresa ganha GENERATE_INVOICES, MARK_OVERDUE,
-- END_WAITING_PERIODS etc. Além disso nada chama o scheduled-jobs-worker.
--
-- O que esta migration faz:
--   * gestor_private.default_scheduled_jobs(): a lista inteira de rotinas padrão de planos
--     (mesma lista e horários da 202609200007), num lugar só;
--   * gestor_private.ensure_default_scheduled_jobs(org): cria as rotinas que faltam para
--     uma empresa de planos (módulo funeral_assistance ou telemedicine, modelo
--     FUNERAL_TELEMEDICINE_V1 ou produto CRUZEIRO_LIFE). Idempotente: não mexe
--     em rotina que já existe (nem horário, nem enabled). Empresa de veículos
--     (Celomar) não ganha nada: as rotinas dela vêm de
--     gestor_private.apply_assets_receivables_template, que não muda;
--   * gatilhos em platform_tenants e tenant_module_entitlements chamam a função
--     quando a empresa é criada ou ganha o módulo de planos;
--   * gestor_private.ensure_default_scheduled_jobs_all(): a mesma coisa para todas as
--     empresas que já existem; roda uma vez no fim desta migration;
--   * gestor_private.schedule_super_gestor_worker(url, função): agenda pelo pg_cron uma
--     chamada pg_net ao worker, com o Bearer lido do Vault na hora de cada
--     execução (o segredo nunca fica gravado em cron.job). NÃO é chamada aqui:
--     ligar o agendamento é passo manual (docs/50_SUPER_GESTOR_AGENDADOR.md);
--   * gestor.scheduler_health_summary(): contagens (sem dado pessoal) para o
--     health detalhado e para scripts/super-gestor-healthcheck.sh.
--
-- Nenhuma lista de tipos (check constraint) é redefinida: todos os tipos usados
-- aqui já estão em scheduled_jobs_job_type_check desde a 202609200005.
begin;

-- ---------------------------------------------------------------------------
-- 1. Próxima execução a partir da expressão
-- ---------------------------------------------------------------------------

-- Mesmos formatos que o scheduled-jobs-worker entende (schedule.ts):
--   "*/N * * * *"  a cada N minutos;
--   "0 * * * *"    na virada de cada hora;
--   "M H * * *"    todo dia às H:M no fuso da rotina;
--   qualquer outro: 24 horas depois.
create or replace function gestor_private.scheduled_job_next_run(
  expression text,
  target_timezone text default 'America/Sao_Paulo',
  from_ts timestamptz default null
)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from timestamptz := coalesce(from_ts, now());
  v_expr text := btrim(regexp_replace(coalesce(expression, ''), '\s+', ' ', 'g'));
  v_tz text := coalesce(nullif(btrim(target_timezone), ''), 'America/Sao_Paulo');
  v_parts text[];
  v_minute integer;
  v_hour integer;
  v_local timestamp;
  v_candidate timestamp;
begin
  begin
    perform pg_catalog.timezone(v_tz, v_from);
  exception when others then
    v_tz := 'America/Sao_Paulo';
  end;

  v_parts := regexp_match(v_expr, '^\*/([0-9]{1,4}) \* \* \* \*$');
  if v_parts is not null and v_parts[1]::integer > 0 then
    return v_from + make_interval(mins => v_parts[1]::integer);
  end if;

  if v_expr = '0 * * * *' then
    return date_trunc('hour', v_from) + interval '1 hour';
  end if;

  v_parts := regexp_match(v_expr, '^([0-9]{1,2}) ([0-9]{1,2}) \* \* \*$');
  if v_parts is not null then
    v_minute := v_parts[1]::integer;
    v_hour := v_parts[2]::integer;
    if v_minute between 0 and 59 and v_hour between 0 and 23 then
      v_local := pg_catalog.timezone(v_tz, v_from);
      v_candidate := date_trunc('day', v_local) + make_interval(hours => v_hour, mins => v_minute);
      if v_candidate <= v_local then
        v_candidate := v_candidate + interval '1 day';
      end if;
      return pg_catalog.timezone(v_tz, v_candidate);
    end if;
  end if;

  return v_from + interval '1 day';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Lista padrão e quem recebe
-- ---------------------------------------------------------------------------

-- Lista inteira das rotinas padrão de planos (igual à 202609200007). Para
-- acrescentar uma rotina, repita a lista toda numa migration nova.
create or replace function gestor_private.default_scheduled_jobs()
returns table (job_type text, schedule_expression text, configuration jsonb)
language sql
immutable
set search_path = ''
as $$
  values
    ('GENERATE_INVOICES', '0 2 * * *', '{}'::jsonb),
    ('MARK_OVERDUE', '0 6 * * *', '{}'::jsonb),
    ('EMIT_DELINQUENCY_EVENTS', '15 6 * * *', '{}'::jsonb),
    ('END_WAITING_PERIODS', '15 6 * * *', '{}'::jsonb),
    ('MAKE_COMMISSIONS_ELIGIBLE', '30 6 * * *', '{}'::jsonb),
    ('RETRY_INTEGRATIONS', '*/10 * * * *', '{}'::jsonb),
    ('MONITOR_DEAD_LETTERS', '*/15 * * * *', '{}'::jsonb),
    ('CHECK_PROVIDER_HEALTH', '*/5 * * * *', '{}'::jsonb),
    ('RECONCILE_MANUAL', '0 4 * * *', '{"requires_provider":"MANUAL"}'::jsonb),
    ('DELIVER_EVA_OUTBOX', '*/5 * * * *', '{"requires_provider":"EVA"}'::jsonb)
$$;

-- Empresa de planos e benefícios (como a Luto Cruzeiro do Sul). O padrão fica
-- neutro: sem módulo, modelo ou produto de planos, a empresa não recebe nada.
create or replace function gestor_private.tenant_uses_plan_jobs(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.tenant_has_plan_contracts(target_organization_id)
    or exists (
      select 1
      from gestor.platform_tenants t
      where t.organization_id = target_organization_id
        and (
          t.vertical_template_code = 'FUNERAL_TELEMEDICINE_V1'
          or t.product_code = 'CRUZEIRO_LIFE'
          or t.config #>> '{product,commercialProductCode}' = 'CRUZEIRO_LIFE'
        )
    );
$$;

-- ---------------------------------------------------------------------------
-- 3. Criação das rotinas (uma empresa e todas)
-- ---------------------------------------------------------------------------

-- Cria só as rotinas que faltam; devolve quantas criou. Rotina já existente
-- fica como está (a equipe pode ter desligado ou mudado o horário).
create or replace function gestor_private.ensure_default_scheduled_jobs(target_organization_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_timezone text;
  v_count integer := 0;
begin
  if target_organization_id is null then
    return 0;
  end if;

  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo')
    into v_timezone
  from gestor.organizations o
  where o.id = target_organization_id;

  if v_timezone is null or not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return 0;
  end if;

  insert into gestor.scheduled_jobs (
    organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
  )
  select
    target_organization_id,
    d.job_type,
    d.schedule_expression,
    v_timezone,
    true,
    d.configuration || '{"source":"default_scheduled_jobs"}'::jsonb,
    gestor_private.scheduled_job_next_run(d.schedule_expression, v_timezone, now())
  from gestor_private.default_scheduled_jobs() d
  on conflict (organization_id, job_type) do nothing;

  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Para as empresas que já existem. Idempotente: pode rodar quantas vezes
-- quiser. Pula empresa suspensa, cancelada ou com falha de provisionamento.
create or replace function gestor_private.ensure_default_scheduled_jobs_all()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_created integer;
  v_orgs integer := 0;
  v_total integer := 0;
begin
  for v_org in
    select t.organization_id
    from gestor.platform_tenants t
    where t.status in ('PROVISIONING', 'TRIAL', 'ACTIVE')
    order by t.created_at
  loop
    v_created := gestor_private.ensure_default_scheduled_jobs(v_org);
    if v_created > 0 then
      v_orgs := v_orgs + 1;
      v_total := v_total + v_created;
    end if;
  end loop;

  return jsonb_build_object('organizations', v_orgs, 'jobsCreated', v_total);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Gatilhos: empresa criada ou módulo de planos ligado
-- ---------------------------------------------------------------------------

-- provision_yatta_tenant grava platform_tenants antes dos módulos; por isso há
-- dois gatilhos: o primeiro pega o modelo/produto, o segundo pega o módulo.
create or replace function gestor_private.platform_tenants_default_jobs()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status in ('PROVISIONING', 'TRIAL', 'ACTIVE') then
    perform gestor_private.ensure_default_scheduled_jobs(new.organization_id);
  end if;
  return new;
end;
$$;

drop trigger if exists platform_tenants_default_jobs on gestor.platform_tenants;
create trigger platform_tenants_default_jobs
after insert or update of status, product_code, vertical_template_code, config
on gestor.platform_tenants
for each row
execute function gestor_private.platform_tenants_default_jobs();

create or replace function gestor_private.module_entitlements_default_jobs()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1
    from gestor.platform_tenants t
    where t.id = new.tenant_id
      and t.status in ('PROVISIONING', 'TRIAL', 'ACTIVE')
  ) then
    perform gestor_private.ensure_default_scheduled_jobs(new.organization_id);
  end if;
  return new;
end;
$$;

drop trigger if exists tenant_module_entitlements_default_jobs on gestor.tenant_module_entitlements;
create trigger tenant_module_entitlements_default_jobs
after insert or update of enabled
on gestor.tenant_module_entitlements
for each row
when (new.enabled and new.module_code in ('funeral_assistance', 'telemedicine'))
execute function gestor_private.module_entitlements_default_jobs();

-- ---------------------------------------------------------------------------
-- 5. Agendamento pelo pg_cron + pg_net (ligado à mão, nunca por migration)
-- ---------------------------------------------------------------------------

-- Nome do segredo no Vault. O valor tem de ser igual ao INTERNAL_API_HMAC_SECRET
-- das Edge Functions.
create or replace function gestor_private.scheduler_secret_name()
returns text
language sql
immutable
set search_path = ''
as $$
  select 'super_gestor_internal_api_hmac_secret'::text;
$$;

-- Workers que podem ser agendados, com a frequência e o corpo padrão.
create or replace function gestor_private.scheduler_worker_targets()
returns table (function_name text, default_schedule text, request_body jsonb)
language sql
immutable
set search_path = ''
as $$
  values
    ('scheduled-jobs-worker', '*/5 * * * *', '{}'::jsonb),
    ('integration-worker', '*/5 * * * *', '{}'::jsonb),
    ('outbox-worker', '*/2 * * * *', '{}'::jsonb),
    ('notification-worker', '*/5 * * * *', '{}'::jsonb),
    ('workflow-worker', '*/5 * * * *', '{}'::jsonb),
    ('rental-operations', '0 * * * *', '{"action":"run-schedule"}'::jsonb)
$$;

-- Comando SQL que o pg_cron executa. Só monta o texto: o Bearer é lido de
-- vault.decrypted_secrets a cada execução e não aparece no comando.
create or replace function gestor_private.scheduler_worker_http_command(
  project_url text,
  function_name text
)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_url text := regexp_replace(btrim(coalesce(project_url, '')), '/+$', '');
  v_body jsonb;
begin
  if v_url !~ '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$' then
    raise exception 'project_url inválida: use https://<project-ref>.supabase.co';
  end if;

  select t.request_body into v_body
  from gestor_private.scheduler_worker_targets() t
  where t.function_name = scheduler_worker_http_command.function_name;
  if v_body is null then
    raise exception 'worker não permitido: %', function_name;
  end if;

  return format(
    $cmd$select net.http_post(
  url := %L,
  headers := jsonb_build_object(
    'Content-Type', 'application/json',
    'Authorization', 'Bearer ' || (
      select s.decrypted_secret from vault.decrypted_secrets s where s.name = %L limit 1
    )
  ),
  body := %L::jsonb,
  timeout_milliseconds := 55000
);$cmd$,
    v_url || '/functions/v1/' || function_name,
    gestor_private.scheduler_secret_name(),
    v_body::text
  );
end;
$$;

-- Liga (ou atualiza) o agendamento de um worker. Pré-requisitos, nesta ordem:
--   1. extensões pg_cron e pg_net ligadas no projeto;
--   2. segredo no Vault: select vault.create_secret('<valor>', 'super_gestor_internal_api_hmac_secret');
--   3. select gestor_private.schedule_super_gestor_worker('https://<ref>.supabase.co');
-- Rodar de novo com o mesmo worker só troca horário/URL (mesmo jobname).
create or replace function gestor_private.schedule_super_gestor_worker(
  project_url text,
  function_name text default 'scheduled-jobs-worker',
  cron_schedule text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule text;
  v_command text;
  v_job_name text := 'super-gestor:' || coalesce(function_name, '');
  v_job_id bigint;
  v_has_secret boolean;
begin
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    raise exception 'pg_cron não está ligado neste projeto (Database > Extensions)';
  end if;
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_net') then
    raise exception 'pg_net não está ligado neste projeto (Database > Extensions)';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Vault indisponível neste projeto';
  end if;

  execute 'select exists (select 1 from vault.decrypted_secrets where name = $1 and coalesce(decrypted_secret, '''') <> '''')'
    into v_has_secret
    using gestor_private.scheduler_secret_name();
  if not v_has_secret then
    raise exception 'segredo % não encontrado no Vault', gestor_private.scheduler_secret_name();
  end if;

  select coalesce(nullif(btrim(cron_schedule), ''), t.default_schedule)
    into v_schedule
  from gestor_private.scheduler_worker_targets() t
  where t.function_name = schedule_super_gestor_worker.function_name;
  if v_schedule is null then
    raise exception 'worker não permitido: %', function_name;
  end if;

  v_command := gestor_private.scheduler_worker_http_command(project_url, function_name);

  execute 'select cron.schedule($1, $2, $3)'
    into v_job_id
    using v_job_name, v_schedule, v_command;

  return jsonb_build_object('jobName', v_job_name, 'jobId', v_job_id, 'schedule', v_schedule);
end;
$$;

-- Desliga o agendamento de um worker (não apaga rotina nem histórico).
create or replace function gestor_private.unschedule_super_gestor_worker(
  function_name text default 'scheduled-jobs-worker'
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job_name text := 'super-gestor:' || coalesce(function_name, '');
  v_exists boolean;
begin
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    return false;
  end if;
  execute 'select exists (select 1 from cron.job where jobname = $1)' into v_exists using v_job_name;
  if not v_exists then
    return false;
  end if;
  execute 'select cron.unschedule($1)' using v_job_name;
  return true;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Resumo para o alerta de saúde (só contagens, todas as empresas)
-- ---------------------------------------------------------------------------

create or replace function gestor.scheduler_health_summary()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with counts as (
    select
      (select count(*) from gestor.dead_letter_events d where d.resolved_at is null)::integer as dead_letters_open,
      (select count(*) from gestor.integration_inbox i where i.status = 'DEAD_LETTER')::integer as inbox_dead_letter,
      (select count(*) from gestor.integration_inbox i where i.status = 'RETRY')::integer as inbox_retry,
      (select count(*) from gestor.integration_outbox o where o.status = 'DEAD_LETTER')::integer as outbox_dead_letter,
      (select count(*) from gestor.integration_outbox o where o.status = 'RETRY')::integer as outbox_retry,
      (select count(*) from gestor.job_runs r
        where r.status = 'FAILED' and r.started_at > now() - interval '24 hours')::integer as job_runs_failed_24h,
      (select count(*) from gestor.workflow_action_runs w where w.status = 'FAILED')::integer as workflow_actions_failed,
      (select count(*) from gestor.scheduled_jobs j where j.enabled)::integer as scheduled_jobs_enabled,
      (select count(*) from gestor.scheduled_jobs j
        where j.enabled and j.locked_at is null and j.next_run_at < now() - interval '30 minutes')::integer as scheduled_jobs_late,
      (select count(*) from gestor.scheduled_jobs j
        where j.locked_at is not null and j.locked_at < now() - interval '30 minutes')::integer as scheduled_jobs_stuck,
      (select max(r.started_at) from gestor.job_runs r) as last_job_run_at
  )
  select jsonb_build_object(
    'checkedAt', now(),
    'deadLettersOpen', c.dead_letters_open,
    'inboxDeadLetter', c.inbox_dead_letter,
    'inboxRetry', c.inbox_retry,
    'outboxDeadLetter', c.outbox_dead_letter,
    'outboxRetry', c.outbox_retry,
    'jobRunsFailed24h', c.job_runs_failed_24h,
    'workflowActionsFailed', c.workflow_actions_failed,
    'failureQueue', c.dead_letters_open + c.job_runs_failed_24h + c.workflow_actions_failed,
    'scheduledJobsEnabled', c.scheduled_jobs_enabled,
    'scheduledJobsLate', c.scheduled_jobs_late,
    'scheduledJobsStuck', c.scheduled_jobs_stuck,
    'lastJobRunAt', c.last_job_run_at
  )
  from counts c;
$$;

-- ---------------------------------------------------------------------------
-- 7. Permissões
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.scheduled_job_next_run(text, text, timestamptz) from public, anon, authenticated;
revoke all on function gestor_private.default_scheduled_jobs() from public, anon, authenticated;
revoke all on function gestor_private.tenant_uses_plan_jobs(uuid) from public, anon, authenticated;
revoke all on function gestor_private.ensure_default_scheduled_jobs(uuid) from public, anon, authenticated;
revoke all on function gestor_private.ensure_default_scheduled_jobs_all() from public, anon, authenticated;
revoke all on function gestor_private.platform_tenants_default_jobs() from public, anon, authenticated;
revoke all on function gestor_private.module_entitlements_default_jobs() from public, anon, authenticated;
revoke all on function gestor_private.scheduler_secret_name() from public, anon, authenticated;
revoke all on function gestor_private.scheduler_worker_targets() from public, anon, authenticated;
revoke all on function gestor_private.scheduler_worker_http_command(text, text) from public, anon, authenticated;
-- Agendar e desagendar: só o dono do banco (postgres), pelo SQL Editor.
revoke all on function gestor_private.schedule_super_gestor_worker(text, text, text) from public, anon, authenticated, service_role;
revoke all on function gestor_private.unschedule_super_gestor_worker(text) from public, anon, authenticated, service_role;
revoke all on function gestor.scheduler_health_summary() from public, anon, authenticated;

grant execute on function gestor_private.scheduled_job_next_run(text, text, timestamptz) to service_role;
grant execute on function gestor_private.ensure_default_scheduled_jobs(uuid) to service_role;
grant execute on function gestor_private.ensure_default_scheduled_jobs_all() to service_role;
grant execute on function gestor.scheduler_health_summary() to service_role;

-- ---------------------------------------------------------------------------
-- 8. Empresas que já existem
-- ---------------------------------------------------------------------------

select gestor_private.ensure_default_scheduled_jobs_all();

commit;

reset search_path;
