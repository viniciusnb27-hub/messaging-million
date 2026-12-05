-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200410_rotinas_carencia_limpeza.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente J2 (Cruzeiro do Sul): duas rotinas que faltaram.
--
-- 1. Fim da carência da telemedicina (END_WAITING_PERIODS).
--    A vida da telemedicina em carência (subscription_members WAITING_CARENCY)
--    só pode ser ativada na EVA depois do fim da carência (worker
--    integration-worker/telemedicine-eva.ts, desiredState). A G26 avisou que
--    nada abria de propósito a conferência das vidas nesse dia: só o gatilho
--    genérico de subscription_members, e só quando a rotina troca a situação
--    do beneficiário (quem já estava ACTIVE com a carência correndo, ou ficou
--    sem conferência porque a rotina não rodou, nunca era conferido). Agora
--    gestor_private.end_waiting_periods, além do que já fazia (beneficiário e assinatura
--    em carência passam a ACTIVE), abre a conferência em
--    telemedicine_life_jobs pelo gestor_private.enqueue_telemedicine_life_job da
--    202610200120 para cada assinatura de TELEMEDICINE da empresa que:
--      * teve beneficiário saindo da carência nesta execução; ou
--      * tem beneficiário com a carência já cumprida, ainda sem vida ativa (ou
--        em ativação) na EVA e sem nenhuma conferência aberta desde o fim da
--        carência (o dia em que a rotina não rodou).
--    Não duplica: o enqueue junta na conferência aberta (uma por assinatura) e
--    o gatilho de subscription_members, que também dispara na troca de
--    situação, cai na mesma conferência. Respeita a empresa: só assinaturas da
--    empresa da rotina, e o enqueue ainda confere empresa, produto
--    TELEMEDICINE e o módulo telemedicine. Assinatura cancelada, suspensa ou
--    ainda sem pagamento não abre conferência por aqui.
--
-- 2. Limpeza dos lotes da carteira preparados e nunca gravados.
--    A H25 (202610200220) guarda os dados protegidos de cada família (resumo
--    e cópia cifrada do CPF, contatos cifrados) em
--    luto_portfolio_import_families.payload até a gravação. Lote que ficou
--    PREPARADO (STAGED), sem aprovação nem gravação, por mais de N dias
--    (padrão 7; configurável em scheduled_jobs.configuration.staleDays, de 1
--    a 365) passa a EXPIRED:
--      * apaga só os dados de preparo: payload e holder_cpf_hash das famílias
--        ainda não gravadas (commit_status PENDING). Ficam o código da
--        família, os números dos contratos e a impressão digital, sem dado
--        pessoal;
--      * nunca toca no que já foi gravado: pessoas, famílias, contratos,
--        luto_portfolio_import_links e import_rows não mudam; lote APPROVED,
--        COMMITTED ou ROLLED_BACK não entra;
--      * o import_jobs do lote fica CANCELLED (o arquivo pode ser preparado de
--        novo: command_stage_luto_portfolio_import reabre o lote como STAGED);
--      * registra em audit_logs (source LUTO_IMPORT, STATE_TRANSITION).
--    Tipo de rotina novo EXPIRE_STAGED_PORTFOLIO_IMPORTS: lista inteira de
--    tipos repetida na check constraint (202610200210 + este) e lista padrão
--    de rotinas das empresas de planos repetida inteira (202610200210 + esta,
--    às 03:30). RUN_COLLECTION_CADENCE continua nascendo por gatilho (H31),
--    fora da lista padrão.
--
-- Isolamento (regra do dono): a rotina nova só nasce em empresa de planos
-- (gestor_private.ensure_default_scheduled_jobs). Celomar e demais empresas de veículos
-- não ganham rotina nova; a limpeza ainda recusa empresa que não é de planos.
-- END_WAITING_PERIODS faz para todas o mesmo de antes; a conferência só abre
-- para assinatura de TELEMEDICINE de empresa com o módulo telemedicine.

-- ---------------------------------------------------------------------------
-- 1. Fim da carência abre a conferência da telemedicina
-- ---------------------------------------------------------------------------

-- Mesma regra da 202609200009 (beneficiário e assinatura em carência passam a
-- ACTIVE), agora com search_path vazio, mais a conferência da telemedicina.
create or replace function gestor_private.end_waiting_periods(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  member_count integer := 0;
  subscription_count integer := 0;
  v_ended uuid[] := array[]::uuid[];
  v_subscription_id uuid;
  v_job_id uuid;
  v_jobs uuid[] := array[]::uuid[];
begin
  if target_organization_id is null then
    return jsonb_build_object('membersActivated', 0, 'subscriptionsActivated', 0, 'telemedicineChecksOpened', 0);
  end if;
  target_date := coalesce(target_date, current_date);

  with ended as (
    update gestor.subscription_members sm
    set status = 'ACTIVE',
        updated_at = timezone('utc', now())
    where sm.organization_id = target_organization_id
      and sm.status = 'WAITING_CARENCY'
      and sm.waiting_period_ends_at <= target_date
    returning sm.subscription_id
  )
  select count(*)::integer, coalesce(array_agg(distinct e.subscription_id), array[]::uuid[])
    into member_count, v_ended
  from ended e;

  update gestor.subscriptions s
  set status = 'ACTIVE',
      active_at = coalesce(s.active_at, timezone('utc', now())),
      updated_at = timezone('utc', now())
  where s.organization_id = target_organization_id
    and s.status = 'WAITING_CARENCY'
    and s.waiting_period_ends_at <= target_date
    and not exists (
      select 1
      from gestor.subscription_members sm
      where sm.subscription_id = s.id
        and sm.status = 'WAITING_CARENCY'
    );
  get diagnostics subscription_count = row_count;

  -- Telemedicina: conferência das vidas para quem saiu da carência agora e
  -- para quem já tinha saído e ficou sem vida e sem conferência.
  for v_subscription_id in
    select s.id
    from gestor.subscriptions s
    where s.organization_id = target_organization_id
      and s.product_code = 'TELEMEDICINE'
      and s.status in ('ACTIVE', 'PROVISIONING', 'WAITING_CARENCY', 'OVERDUE')
      and (
        s.id = any (v_ended)
        or exists (
          select 1
          from gestor.subscription_members sm
          left join gestor.telemedicine_enrollments te
            on te.subscription_member_id = sm.id
           and te.organization_id = target_organization_id
          where sm.subscription_id = s.id
            and sm.organization_id = target_organization_id
            and sm.status = 'ACTIVE'
            and sm.waiting_period_ends_at is not null
            and sm.waiting_period_ends_at <= target_date
            and coalesce(te.status, '') not in ('ACTIVE', 'PROVISIONING')
            and not exists (
              select 1
              from gestor.telemedicine_life_jobs j
              where j.subscription_id = s.id
                and j.organization_id = target_organization_id
                and j.created_at >= sm.waiting_period_ends_at::timestamp
            )
        )
      )
    order by s.id
  loop
    v_job_id := gestor_private.enqueue_telemedicine_life_job(
      target_organization_id, v_subscription_id, 'MEMBER',
      'telemedicine.waiting_period.ended', target_date::text
    );
    if v_job_id is not null and not (v_job_id = any (v_jobs)) then
      v_jobs := v_jobs || v_job_id;
    end if;
  end loop;

  return jsonb_build_object(
    'membersActivated', member_count,
    'subscriptionsActivated', subscription_count,
    'telemedicineChecksOpened', cardinality(v_jobs)
  );
end;
$$;

revoke all on function gestor_private.end_waiting_periods(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.end_waiting_periods(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Lote da carteira expirado
-- ---------------------------------------------------------------------------

-- Lista inteira das situações do lote (202610200220) mais EXPIRED.
alter table gestor.luto_portfolio_imports
  drop constraint if exists luto_portfolio_imports_status_check;
alter table gestor.luto_portfolio_imports
  add constraint luto_portfolio_imports_status_check
  check (status in ('STAGED', 'APPROVED', 'COMMITTED', 'ROLLED_BACK', 'EXPIRED'));

alter table gestor.luto_portfolio_imports
  add column if not exists expired_at timestamptz;

-- Dias que o lote pode ficar preparado. Fora de 1..365 (ou ausente) = 7.
create or replace function gestor_private.luto_import_stale_days(value text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case
    when value ~ '^[0-9]{1,3}$' and value::integer between 1 and 365 then value::integer
    else 7
  end;
$$;

revoke all on function gestor_private.luto_import_stale_days(text) from public, anon, authenticated;
grant execute on function gestor_private.luto_import_stale_days(text) to service_role;

-- Marca como EXPIRED os lotes STAGED parados há mais de stale_days dias
-- (desde a última parte preparada) e apaga só os dados de preparo das
-- famílias ainda não gravadas. Devolve contagens, sem dado pessoal.
create or replace function gestor_private.expire_stale_luto_portfolio_imports(
  target_organization_id uuid,
  stale_days integer default null,
  target_time timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_days integer := gestor_private.luto_import_stale_days(stale_days::text);
  v_now timestamptz := coalesce(target_time, timezone('utc', now()));
  v_limit timestamptz;
  v_import gestor.luto_portfolio_imports%rowtype;
  v_cleared integer;
  v_expired integer := 0;
  v_cleared_total integer := 0;
begin
  if target_organization_id is null then
    raise exception using errcode = '22023', message = 'Empresa obrigatória.';
  end if;

  if not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object(
      'organizationId', target_organization_id, 'skipped', 'NOT_PLAN_TENANT',
      'expired', 0, 'familiesCleared', 0
    );
  end if;

  v_limit := v_now - make_interval(days => v_days);

  -- Mesma trava da preparação e da gravação (202610200220): não expira um
  -- lote que alguém está preparando ou gravando agora.
  perform pg_advisory_xact_lock(hashtextextended('luto-import:' || target_organization_id::text, 0));

  for v_import in
    select i.*
    from gestor.luto_portfolio_imports i
    where i.organization_id = target_organization_id
      and i.status = 'STAGED'
      and i.approved_at is null
      and i.committed_at is null
      and coalesce(i.staged_at, i.created_at) < v_limit
    order by coalesce(i.staged_at, i.created_at), i.import_job_id
    for update
  loop
    update gestor.luto_portfolio_import_families f
    set payload = null,
        holder_cpf_hash = null
    where f.import_job_id = v_import.import_job_id
      and f.organization_id = target_organization_id
      and f.commit_status = 'PENDING'
      and (f.payload is not null or f.holder_cpf_hash is not null);
    get diagnostics v_cleared = row_count;

    update gestor.luto_portfolio_imports i
    set status = 'EXPIRED',
        expired_at = v_now,
        options = '{}'::jsonb,
        summary = i.summary || jsonb_build_object(
          'expired', jsonb_build_object(
            'at', v_now,
            'staleDays', v_days,
            'stagedAt', v_import.staged_at,
            'familiesCleared', v_cleared
          )
        )
    where i.import_job_id = v_import.import_job_id;

    update gestor.import_jobs j
    set status = 'CANCELLED',
        completed_at = v_now
    where j.id = v_import.import_job_id
      and j.organization_id = target_organization_id
      and j.status not in ('COMPLETED', 'COMPLETED_WITH_ERRORS', 'CANCELLED');

    insert into gestor.audit_logs (
      organization_id, actor_profile_id, request_id, source, table_name, record_id, operation,
      old_data, new_data, metadata
    ) values (
      target_organization_id, null, null, 'LUTO_IMPORT', 'luto_portfolio_imports',
      v_import.import_job_id::text, 'STATE_TRANSITION',
      jsonb_build_object('status', 'STAGED'),
      jsonb_build_object('status', 'EXPIRED'),
      jsonb_build_object(
        'reason', 'STAGED_TOO_LONG',
        'job', 'EXPIRE_STAGED_PORTFOLIO_IMPORTS',
        'staleDays', v_days,
        'stagedAt', v_import.staged_at,
        'families', v_import.families,
        'familiesCleared', v_cleared
      )
    );

    v_expired := v_expired + 1;
    v_cleared_total := v_cleared_total + v_cleared;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'staleDays', v_days,
    'expired', v_expired,
    'familiesCleared', v_cleared_total
  );
end;
$$;

revoke all on function gestor_private.expire_stale_luto_portfolio_imports(uuid, integer, timestamptz) from public, anon, authenticated;
grant execute on function gestor_private.expire_stale_luto_portfolio_imports(uuid, integer, timestamptz) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Tipo de rotina novo e lista padrão de rotinas
-- ---------------------------------------------------------------------------

-- Lista inteira: a da 202610200210 + EXPIRE_STAGED_PORTFOLIO_IMPORTS. Antes de
-- trocar, confere que a constraint atual não tem tipo fora desta lista (outra
-- frente pode ter acrescentado um): nesse caso para com erro em vez de apagar
-- o tipo da outra frente.
do $$
declare
  v_definition text;
  v_current text[];
  v_full text[] := array[
    'GENERATE_INVOICES',
    'CREATE_EXTERNAL_CHARGES',
    'MARK_OVERDUE',
    'EMIT_DELINQUENCY_EVENTS',
    'SUSPEND_BENEFITS',
    'END_WAITING_PERIODS',
    'MAKE_COMMISSIONS_ELIGIBLE',
    'RECONCILE_MANUAL',
    'DELIVER_EVA_OUTBOX',
    'RETRY_INTEGRATIONS',
    'MONITOR_DEAD_LETTERS',
    'CHECK_PROVIDER_HEALTH',
    'PURGE_TEMPORARY_FILES',
    'GENERATE_ASSET_RECEIVABLES',
    'MARK_ASSET_RECEIVABLES_OVERDUE',
    'EXPIRE_PUBLIC_PAYMENT_SESSIONS',
    'RUN_COLLECTION_CADENCE',
    'EXPIRE_VEHICLE_RESERVATIONS',
    'ISSUE_PLAN_GATEWAY_CHARGES',
    'EXPIRE_STAGED_PORTFOLIO_IMPORTS'
  ];
  v_unknown text[];
begin
  select pg_get_constraintdef(c.oid)
    into v_definition
  from pg_constraint c
  where c.conrelid = 'gestor.scheduled_jobs'::regclass
    and c.conname = 'scheduled_jobs_job_type_check';

  if v_definition is not null then
    select array_agg(distinct s.value order by s.value)
      into v_current
    from (
      select (regexp_matches(v_definition, '([A-Z][A-Z0-9_]{2,})', 'g'))[1] as value
    ) s
    where s.value not in ('ANY', 'ARRAY', 'TEXT', 'CHECK', 'JOB_TYPE');

    select array_agg(value) into v_unknown
    from unnest(coalesce(v_current, array[]::text[])) as value
    where value <> all (v_full);
    if v_unknown is not null then
      raise exception 'scheduled_jobs_job_type_check tem tipos fora da lista da J2: %', v_unknown;
    end if;

    alter table gestor.scheduled_jobs drop constraint scheduled_jobs_job_type_check;
  end if;

  alter table gestor.scheduled_jobs
    add constraint scheduled_jobs_job_type_check
    check (job_type in (
      'GENERATE_INVOICES',
      'CREATE_EXTERNAL_CHARGES',
      'MARK_OVERDUE',
      'EMIT_DELINQUENCY_EVENTS',
      'SUSPEND_BENEFITS',
      'END_WAITING_PERIODS',
      'MAKE_COMMISSIONS_ELIGIBLE',
      'RECONCILE_MANUAL',
      'DELIVER_EVA_OUTBOX',
      'RETRY_INTEGRATIONS',
      'MONITOR_DEAD_LETTERS',
      'CHECK_PROVIDER_HEALTH',
      'PURGE_TEMPORARY_FILES',
      'GENERATE_ASSET_RECEIVABLES',
      'MARK_ASSET_RECEIVABLES_OVERDUE',
      'EXPIRE_PUBLIC_PAYMENT_SESSIONS',
      'RUN_COLLECTION_CADENCE',
      'EXPIRE_VEHICLE_RESERVATIONS',
      'ISSUE_PLAN_GATEWAY_CHARGES',
      'EXPIRE_STAGED_PORTFOLIO_IMPORTS'
    ));
end;
$$;

-- Lista inteira das rotinas padrão de planos (202610200210), mais
-- EXPIRE_STAGED_PORTFOLIO_IMPORTS às 03:30 com o padrão de 7 dias.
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
    ('SUSPEND_BENEFITS', '0 7 * * *', '{}'::jsonb),
    ('ISSUE_PLAN_GATEWAY_CHARGES', '0 8 * * *', '{"requires_provider":"ASAAS"}'::jsonb),
    ('EXPIRE_STAGED_PORTFOLIO_IMPORTS', '30 3 * * *', '{"staleDays":7}'::jsonb),
    ('RETRY_INTEGRATIONS', '*/10 * * * *', '{}'::jsonb),
    ('MONITOR_DEAD_LETTERS', '*/15 * * * *', '{}'::jsonb),
    ('CHECK_PROVIDER_HEALTH', '*/5 * * * *', '{}'::jsonb),
    ('RECONCILE_MANUAL', '0 4 * * *', '{"requires_provider":"MANUAL"}'::jsonb),
    ('DELIVER_EVA_OUTBOX', '*/5 * * * *', '{"requires_provider":"EVA"}'::jsonb)
$$;

revoke all on function gestor_private.default_scheduled_jobs() from public, anon, authenticated;

-- Mesma definição da 202610200030 (todos os tipos repetidos), mais
-- EXPIRE_STAGED_PORTFOLIO_IMPORTS, com os dias lidos da configuração da
-- rotina (staleDays; fora de 1..365 = 7).
create or replace function gestor_private.run_safe_job_handler(
  target_job_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  job_row gestor.scheduled_jobs%rowtype;
  result jsonb;
begin
  select * into job_row
  from gestor.scheduled_jobs
  where id = target_job_id;

  if job_row.id is null then
    raise exception 'Scheduled job not found: %', target_job_id;
  end if;

  result := case job_row.job_type
    when 'GENERATE_INVOICES' then
      gestor_private.generate_due_invoices(job_row.organization_id, current_date)
      || jsonb_build_object('plans', gestor_private.plan_generate_invoices(job_row.organization_id, null))
    when 'MARK_OVERDUE' then
      gestor_private.mark_overdue_invoices(job_row.organization_id, current_date)
      || jsonb_build_object('planObligationsOverdue', gestor_private.mark_plan_obligations_overdue(job_row.organization_id, null))
    when 'SUSPEND_BENEFITS' then gestor_private.plan_apply_delinquency(job_row.organization_id, null)
    when 'EMIT_DELINQUENCY_EVENTS' then gestor_private.emit_delinquency_events(job_row.organization_id, current_date)
    when 'END_WAITING_PERIODS' then gestor_private.end_waiting_periods(job_row.organization_id, current_date)
    when 'MAKE_COMMISSIONS_ELIGIBLE' then gestor_private.make_commissions_eligible(job_row.organization_id, timezone('utc', now()))
    when 'GENERATE_ASSET_RECEIVABLES' then gestor_private.generate_due_asset_receivables(job_row.organization_id, current_date + 31)
    when 'MARK_ASSET_RECEIVABLES_OVERDUE' then gestor_private.mark_asset_receivables_overdue(job_row.organization_id, current_date)
    when 'EXPIRE_PUBLIC_PAYMENT_SESSIONS' then gestor_private.expire_public_payment_sessions(job_row.organization_id, timezone('utc', now()))
    when 'EXPIRE_VEHICLE_RESERVATIONS' then jsonb_build_object(
      'expired', gestor_private.expire_vehicle_reservations_for_organization(job_row.organization_id, null)
    )
    when 'EXPIRE_STAGED_PORTFOLIO_IMPORTS' then gestor_private.expire_stale_luto_portfolio_imports(
      job_row.organization_id,
      gestor_private.luto_import_stale_days(job_row.configuration->>'staleDays'),
      timezone('utc', now())
    )
    else jsonb_build_object(
      'status', 'DELEGATED',
      'jobType', job_row.job_type,
      'message', 'Requires provider-specific worker'
    )
  end;

  return result;
end;
$$;

revoke all on function gestor_private.run_safe_job_handler(uuid) from public, anon, authenticated;
grant execute on function gestor_private.run_safe_job_handler(uuid) to service_role;

-- Empresas de planos que já existem ganham a rotina nova (idempotente: não
-- mexe em rotina existente).
select gestor_private.ensure_default_scheduled_jobs_all();

commit;

reset search_path;
