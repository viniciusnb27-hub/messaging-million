-- Diretoria: números que batem entre Cockpit, Visão geral, Saúde dos sistemas e Equipe (rodada final, frente 15).
--
-- Achados em produção (somente leitura, 25/10/2026):
--   * Cockpit: "Aquecendo" lia chip_warmups.status = 'warming', valor que a tabela nunca grava
--     (só 'connected'/'disconnected'): sempre 0. A etapa de aquecimento mora no grupo de chips
--     (private.eva_chip_pool_members.stage), que o Cockpit (SECURITY INVOKER) não lê.
--   * Cockpit: a inadimplência dividia TODO o atraso pelo faturado só do mês (passava de 100%).
--     Agora devolve também o faturado até hoje, a base honesta da taxa.
--   * Saúde dos sistemas: "com falha" ignorava chip desconectado sem sequência de falhas, e o
--     total misturava chips sem empresa com os da empresa. Passa a devolver quantos chips não
--     estão atribuídos a nenhuma empresa e a contar "fora do ar" como a Visão geral e o Cockpit
--     (não conectado, ou com o circuito aberto).
--   * Saúde dos sistemas: o Agendador aparecia "Normal" lendo job_leases com batimento de até
--     100 dias (rotinas que hoje rodam pelo agendador da VPS, que não deixa batimento no banco).
--     Só as reservas dos últimos 7 dias entram.
--
-- Novo: public.eva_diretoria_atencao(empresa), só contagens sem dado pessoal, para os atalhos
-- do Cockpit e do hub da Diretoria: cortesia (ativas, vencendo em 7 dias, paga por fora),
-- degustação, carência/suspensão, notas fiscais com erro e chips aquecendo. Nada aqui grava,
-- chama provedor, liga flag ou gera cobrança.
-- dono: nenhuma flag nova; eva.system_health_alerts (só lida aqui) segue ligada e desligada pelo dono da Diretoria.
begin;

-- 1. Cockpit: mesma assinatura, SECURITY INVOKER como antes. Mudanças: sem 'warming' (vai para
--    eva_diretoria_atencao) e 'billed_to_date_cents' na inadimplência.
create or replace function public.eva_cockpit_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_tz constant text := 'America/Sao_Paulo';
  v_now timestamptz := now();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_month_first date := date_trunc('month', (now() at time zone 'America/Sao_Paulo'))::date;
  v_day_start timestamptz;
  v_week_start timestamptz;
  v_month_start timestamptz;
  v_funnel_start timestamptz;
  v_result jsonb;
begin
  if p_empresa_id is null then
    raise exception 'eva_cockpit_empresa_required' using errcode = '22023';
  end if;

  v_day_start := v_today::timestamp at time zone v_tz;
  v_week_start := date_trunc('week', v_today::timestamp) at time zone v_tz;
  v_month_start := v_month_first::timestamp at time zone v_tz;
  v_funnel_start := (v_today - 6)::timestamp at time zone v_tz;

  select jsonb_build_object(
    'generated_at', v_now,
    'sales', (
      select jsonb_build_object(
        'today_cents', coalesce(sum(p.amount_cents) filter (where p.paid_at >= v_day_start), 0),
        'week_cents', coalesce(sum(p.amount_cents) filter (where p.paid_at >= v_week_start), 0),
        'month_cents', coalesce(sum(p.amount_cents) filter (where p.paid_at >= v_month_start), 0),
        'today_count', count(*) filter (where p.paid_at >= v_day_start),
        'week_count', count(*) filter (where p.paid_at >= v_week_start),
        'month_count', count(*) filter (where p.paid_at >= v_month_start)
      )
      from public.eva_finance_payments p
      where p.empresa_id = p_empresa_id
        and p.status = 'confirmed'
        and p.paid_at >= least(v_month_start, v_week_start)
    ),
    'funnel', jsonb_build_object(
      'days', 7,
      'sent', (
        select count(*)
        from public.blast_contacts c
        join public.blast_campaigns k on k.id = c.campaign_id
        where k.empresa_id = p_empresa_id
          and c.status in ('sent', 'replied')
          and c.sent_at >= v_funnel_start
      ),
      'replied', (
        select count(*)
        from public.blast_contacts c
        join public.blast_campaigns k on k.id = c.campaign_id
        where k.empresa_id = p_empresa_id
          and c.status = 'replied'
          and c.sent_at >= v_funnel_start
      ),
      'signups', (
        select count(*)
        from public.crm_leads l
        where l.empresa_id = p_empresa_id
          and l.created_at >= v_funnel_start
          and (
            l.routing_source = 'campaign_qualified_reply'
            or exists (
              select 1
              from public.blast_contacts c
              join public.blast_campaigns k on k.id = c.campaign_id
              where c.lead_id = l.id and k.empresa_id = p_empresa_id
            )
          )
      ),
      'pix_generated', (
        select count(*)
        from public.eva_finance_installments i
        where i.empresa_id = p_empresa_id
          and i.external_charge_id is not null
          and i.created_at >= v_funnel_start
      ),
      'pix_paid', (
        select count(*)
        from public.eva_finance_payments p
        where p.empresa_id = p_empresa_id
          and p.status = 'confirmed'
          and p.paid_at >= v_funnel_start
      )
    ),
    'recurring', (
      select jsonb_build_object(
        'month_cents', coalesce(sum(i.amount_cents), 0),
        'active_contracts', count(distinct i.contract_id)
      )
      from public.eva_finance_installments i
      join public.eva_finance_contracts ct on ct.id = i.contract_id
      where i.empresa_id = p_empresa_id
        and ct.status = 'active'
        and i.status <> 'cancelled'
        and i.due_date >= v_month_first
        and i.due_date < (v_month_first + interval '1 month')::date
    ),
    'delinquency', (
      select jsonb_build_object(
        'overdue_count', count(*) filter (where i.status in ('pending', 'overdue') and i.due_date < v_today),
        'overdue_cents', coalesce(sum(i.amount_cents) filter (where i.status in ('pending', 'overdue') and i.due_date < v_today), 0),
        'billed_month_cents', coalesce(sum(i.amount_cents) filter (
          where i.status <> 'cancelled' and i.due_date >= v_month_first
            and i.due_date < (v_month_first + interval '1 month')::date), 0),
        -- Base da taxa: tudo o que já venceu até hoje (sem cancelado). O atraso pode vir de
        -- meses anteriores, então dividir só pelo faturado do mês passava de 100%.
        'billed_to_date_cents', coalesce(sum(i.amount_cents) filter (
          where i.status <> 'cancelled' and i.due_date <= v_today), 0)
      )
      from public.eva_finance_installments i
      where i.empresa_id = p_empresa_id
        and i.status <> 'cancelled'
        and i.due_date < (v_month_first + interval '1 month')::date
    ),
    'chips', (
      with assigned as (
        select d.status, d.circuit_open_until
        from public.devices d
        where exists (
          select 1 from public.device_empresa_assignments a
          where a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
        )
      )
      select jsonb_build_object(
        'healthy', count(*) filter (where status = 'connected' and (circuit_open_until is null or circuit_open_until <= v_now)),
        'down', count(*) filter (where status in ('disconnected', 'error')
          or (status = 'connected' and circuit_open_until > v_now)),
        'total', count(*)
      )
      from assigned
    ),
    'campaigns', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb)
      from (
        select k.id, k.name, k.status, k.total_contacts, k.sent_count, k.created_at,
          (select count(*) from public.blast_contacts c where c.campaign_id = k.id and c.status = 'replied') as replied_count
        from public.blast_campaigns k
        where k.empresa_id = p_empresa_id and k.status in ('running', 'pending')
        order by k.created_at desc
        limit 8
      ) t
    ),
    'pending_approvals', jsonb_build_object(
      'campaigns', (
        select count(*) from public.crm_campaign_approvals a
        where a.empresa_id = p_empresa_id and a.status = 'requested'
      ),
      'items', (
        select coalesce(jsonb_agg(to_jsonb(t) order by t.requested_at desc), '[]'::jsonb)
        from (
          select a.campaign_id, a.campaign_kind, a.requested_at, k.name
          from public.crm_campaign_approvals a
          left join public.blast_campaigns k on k.id = a.campaign_id and a.campaign_kind = 'whatsapp'
          where a.empresa_id = p_empresa_id and a.status = 'requested'
          order by a.requested_at desc
          limit 5
        ) t
      )
    ),
    -- Placeholder until the Frente 2 token-cost table lands.
    'ai_cost', null
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function public.eva_cockpit_snapshot(uuid) from public, anon;
grant execute on function public.eva_cockpit_snapshot(uuid) to authenticated;

comment on function public.eva_cockpit_snapshot(uuid) is
  'Read-only owner cockpit snapshot (sales, funnel, recurring, delinquency, chips, campaigns, approvals). SECURITY INVOKER: RLS of each table applies.';

-- 2. Contagens de atenção da Diretoria. SECURITY DEFINER (justificativa): lê tabelas do schema
--    private (cortesia, degustação, grupo de chips), sem GRANT para a API. Autoriza dentro:
--    membro da empresa com executive.read; service_role não entra. Devolve só números.
create or replace function public.eva_diretoria_atencao(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_now timestamptz := pg_catalog.now();
  v_grace integer;
  v_courtesy jsonb;
  v_trial jsonb;
  v_overdue jsonb;
  v_nfse jsonb;
  v_chips jsonb;
  v_quality bigint;
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or p_empresa_id is null
     or not coalesce(private.eva_has_capability(p_empresa_id, v_user, 'executive.read'), false) then
    raise exception 'eva_diretoria_atencao_forbidden' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'active', count(*) filter (where k.status = 'ATIVA'),
    'ending_7d', count(*) filter (
      where k.status = 'ATIVA' and k.paid_externally_at is null and k.ends_at <= v_now + interval '7 days'),
    'paid_externally', count(*) filter (where k.status = 'ATIVA' and k.paid_externally_at is not null),
    'alerts_open', (
      select count(*) from public.eva_data_quality_issues i
      where i.empresa_id = p_empresa_id and i.status = 'OPEN' and i.issue_code = 'clinic_courtesy_ending_soon')
  ) into v_courtesy
  from private.eva_clinic_courtesies k
  where k.empresa_id = p_empresa_id;

  select jsonb_build_object(
    'active', count(*) filter (where d.status = 'ATIVA'),
    'waiting_portal', count(*) filter (where d.status = 'CONCEDIDA'),
    'identity_review', (
      select count(*) from public.eva_data_quality_issues i
      where i.empresa_id = p_empresa_id and i.status = 'OPEN' and i.issue_code = 'clinic_degustacao_identity_review')
  ) into v_trial
  from private.eva_clinic_degustacoes d
  where d.empresa_id = p_empresa_id;

  -- Carência: dias depois do vencimento mais antigo em aberto (padrão 10, por empresa).
  v_grace := coalesce(
    (select s.suspension_grace_days from private.eva_client_status_settings s where s.empresa_id = p_empresa_id), 10);
  select jsonb_build_object(
    'grace_days', v_grace,
    'in_grace', count(*) filter (where c.status <> 'suspended' and v_today <= o.oldest_due + v_grace),
    'suspended', count(*) filter (where c.status = 'suspended' or v_today > o.oldest_due + v_grace)
  ) into v_overdue
  from (
    select i.contract_id, min(i.due_date) as oldest_due
    from public.eva_finance_installments i
    where i.empresa_id = p_empresa_id
      and i.status in ('pending', 'overdue', 'partial')
      and i.due_date < v_today
      and i.legacy_source is distinct from 'eva_patient_plan_upgrade'
    group by i.contract_id
  ) o
  join public.eva_finance_contracts c on c.id = o.contract_id
  where c.empresa_id = p_empresa_id and c.status in ('active', 'suspended');

  select jsonb_build_object(
    'error', count(*) filter (where n.status = 'ERRO'),
    'pending', count(*) filter (where n.status = 'PENDENTE'),
    'issued_month', count(*) filter (
      where n.status = 'EMITIDA'
        and (n.issued_at at time zone 'America/Sao_Paulo')::date >= date_trunc('month', v_today::timestamp)::date)
  ) into v_nfse
  from public.eva_nfse_invoices n
  where n.empresa_id = p_empresa_id;

  select jsonb_build_object(
    'warming', count(*) filter (where m.stage in ('aquecimento', 'rampa')),
    'active', count(*) filter (where m.stage = 'ativo'),
    'quarantine', count(*) filter (where m.stage = 'quarentena')
  ) into v_chips
  from private.eva_chip_pool_members m
  where m.empresa_id = p_empresa_id;

  select count(*) into v_quality
  from public.eva_data_quality_issues i
  where i.empresa_id = p_empresa_id and i.status = 'OPEN';

  return jsonb_build_object(
    'generated_at', v_now,
    'courtesy', coalesce(v_courtesy, jsonb_build_object('active', 0, 'ending_7d', 0, 'paid_externally', 0, 'alerts_open', 0)),
    'trial', coalesce(v_trial, jsonb_build_object('active', 0, 'waiting_portal', 0, 'identity_review', 0)),
    'overdue', coalesce(v_overdue, jsonb_build_object('grace_days', v_grace, 'in_grace', 0, 'suspended', 0)),
    'nfse', coalesce(v_nfse, jsonb_build_object('error', 0, 'pending', 0, 'issued_month', 0)),
    'chips', coalesce(v_chips, jsonb_build_object('warming', 0, 'active', 0, 'quarantine', 0)),
    'data_quality_open', v_quality
  );
end;
$$;

revoke all on function public.eva_diretoria_atencao(uuid) from public, anon, service_role;
grant execute on function public.eva_diretoria_atencao(uuid) to authenticated;

comment on function public.eva_diretoria_atencao(uuid) is
  'Contagens (sem dado pessoal) de cortesia, degustação, carência, notas fiscais e chips aquecendo para a Diretoria. SECURITY DEFINER: lê o schema private; exige executive.read na empresa.';

-- 3. Saúde dos sistemas: corpo de 20261024*/trem 18 com três ajustes (marcados com 20261026730000).
create or replace function public.eva_c_level_system_health()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public', 'private'
set statement_timeout to '5s'
as $fn$
declare
  v_user uuid := auth.uid();
  v_now timestamptz := now();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_queues jsonb;
  v_leases jsonb;
  v_chips jsonb;
  v_devices jsonb;
  v_alerts_enabled boolean;
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'eva_system_health_c_level_owner_required' using errcode = '42501';
  end if;

  with queue as (
    -- WhatsApp replies waiting for the process-message worker.
    select
      'agent_message_jobs'::text as key,
      'Respostas do WhatsApp na fila'::text as label,
      'process-message-worker'::text as worker,
      300 as threshold_seconds,
      count(*) as pending,
      count(*) filter (where j.created_at < v_now - interval '5 minutes') as stale,
      extract(epoch from v_now - min(j.created_at))::bigint as oldest_age_seconds,
      0::bigint as escalated
    from public.agent_message_jobs j
    where j.status = 'pending'
    union all
    -- Asaas webhooks waiting for the inbox worker.
    select
      'asaas_event_inbox',
      'Eventos do Asaas a processar',
      'asaas-payment-inbox-worker',
      300,
      count(*) filter (where i.status = 'PENDING_PROCESSING'),
      count(*) filter (
        where i.status = 'PENDING_PROCESSING' and i.received_at < v_now - interval '5 minutes'
      ),
      extract(epoch from v_now - min(i.received_at) filter (where i.status = 'PENDING_PROCESSING'))::bigint,
      count(*) filter (where i.status = 'HELD')
    from private.eva_finance_asaas_event_inbox i
    where i.status in ('PENDING_PROCESSING', 'HELD')
    union all
    -- Patient OTPs not yet handed to the WhatsApp outbox (self-registration,
    -- first access and password recovery), still within their validity.
    select
      'patient_otp_delivery',
      'Códigos de acesso do paciente aguardando envio',
      'eva-patient-first-access-otp-worker',
      120,
      count(*),
      count(*) filter (where o.created_at < v_now - interval '2 minutes'),
      extract(epoch from v_now - min(o.created_at))::bigint,
      0::bigint
    from (
      select c.created_at
      from private.eva_patient_self_registration_challenges c
      where c.status = 'PENDING_DELIVERY' and c.expires_at > v_now
      union all
      select c.created_at
      from private.eva_patient_first_access_otp_challenges c
      where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
      union all
      select c.created_at
      from private.eva_patient_password_recovery_challenges c
      where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
    ) o
    union all
    -- LSX (clinic) financial reconciliations with an unknown outcome.
    -- `escalated` counts the ones that already exhausted the automatic retries.
    select
      'lsx_reconciliation_unknown',
      'Conciliações da clínica (LSX) sem resposta',
      'asaas-payment-inbox-worker',
      0,
      count(*),
      count(*),
      extract(epoch from v_now - min(r.updated_at))::bigint,
      count(*) filter (where r.attempts >= 6)
    from private.eva_clinic_financial_reconciliations r
    where r.status = 'UNKNOWN'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', q.key,
      'label', q.label,
      'worker', q.worker,
      'pending', q.pending,
      'stale', q.stale,
      'escalated', q.escalated,
      'oldestAgeSeconds', q.oldest_age_seconds,
      'thresholdSeconds', q.threshold_seconds,
      'status', case
        when q.escalated > 0 and q.key <> 'asaas_event_inbox' then 'critical'
        when q.stale > 0 and coalesce(q.oldest_age_seconds, 0) > greatest(q.threshold_seconds, 300) * 6
          then 'critical'
        when q.stale > 0 or q.escalated > 0 then 'attention'
        else 'ok'
      end
    ) order by q.key), '[]'::jsonb)
  into v_queues
  from queue q;

  -- The scheduler keeps its per-job state in a file on the VPS; the database
  -- only sees the leases of the jobs that take one. 20261026730000: only leases
  -- touched in the last 7 days count (older ones are finished campaigns and jobs
  -- that moved to the VPS scheduler, and made the card look healthy for nothing).
  select coalesce(jsonb_agg(jsonb_build_object(
      'job', l.job_name,
      'lockedUntil', l.locked_until,
      'updatedAt', l.updated_at,
      'ageSeconds', extract(epoch from v_now - l.updated_at)::bigint
    ) order by l.job_name), '[]'::jsonb)
  into v_leases
  from private.job_leases l
  where l.updated_at > v_now - interval '7 days';

  with chip as (
    select
      d.id,
      d.name,
      d.status::text as status,
      coalesce(u.sent_count, 0) as sent_today,
      coalesce(cap.daily_limit, 200) as daily_limit,
      coalesce(d.failure_streak, 0) as failure_streak,
      coalesce(d.circuit_open_until > v_now, false) as circuit_open,
      d.last_health_check_at,
      not exists (
        select 1 from public.device_empresa_assignments a
        where a.device_id = d.id and a.released_at is null
      ) as unassigned
    from public.devices d
    left join public.device_daily_usage u on u.device_id = d.id and u.day = v_today
    left join lateral (
      select max(ad.daily_limit) as daily_limit
      from public.agent_devices ad
      where ad.device_id = d.id
    ) cap on true
  )
  select
    jsonb_build_object(
      'total', count(*),
      'connected', count(*) filter (where c.status = 'connected' and not c.circuit_open),
      -- 20261026730000: "fora do ar" = não conectado ou circuito aberto, a mesma conta da
      -- Visão geral e do Cockpit (antes só contava quem tinha sequência de falhas).
      'failing', count(*) filter (where c.status <> 'connected' or c.circuit_open),
      'unassigned', count(*) filter (where c.unassigned),
      'sentToday', coalesce(sum(c.sent_today), 0),
      'capacityToday', coalesce(sum(c.daily_limit) filter (where c.status = 'connected'), 0),
      'nearCap', count(*) filter (where c.sent_today >= c.daily_limit * 0.9),
      'day', v_today
    ),
    coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id,
      'name', c.name,
      'status', c.status,
      'sentToday', c.sent_today,
      'dailyLimit', c.daily_limit,
      'failureStreak', c.failure_streak,
      'circuitOpen', c.circuit_open,
      'lastHealthCheckAt', c.last_health_check_at,
      'unassigned', c.unassigned
    ) order by c.circuit_open desc, c.failure_streak desc, c.sent_today desc), '[]'::jsonb)
  into v_chips, v_devices
  from chip c;

  select coalesce(d.enabled, false)
  into v_alerts_enabled
  from private.eva_feature_flag_defaults d
  where d.flag_key = 'eva.system_health_alerts';

  return jsonb_build_object(
    'generatedAt', v_now,
    'queues', v_queues,
    'scheduler', jsonb_build_object('leases', v_leases),
    'chips', v_chips || jsonb_build_object('devices', v_devices),
    'alerts', jsonb_build_object(
      'flag', 'eva.system_health_alerts',
      'enabled', coalesce(v_alerts_enabled, false)
    )
  );
end;
$fn$;

-- ACL da função de Saúde (só o dono da Diretoria a abre; a checagem é no corpo): igual à de antes.
revoke all on function public.eva_c_level_system_health() from public, anon, service_role;
grant execute on function public.eva_c_level_system_health() to authenticated;

notify pgrst, 'reload schema';
commit;
