-- eva_cockpit_signups_fix_20261025: o cockpit (20261025170000) lia crm_leads.source_campaign_id,
-- coluna que não existe; a RPC falhava inteira ("column l.source_campaign_id does not exist")
-- e a tela /cockpit não abria. "Cadastros" do funil passa a ser: lead da empresa criado na
-- janela que veio de campanha (ligado por blast_contacts.lead_id a uma campanha da empresa,
-- ou qualificado por resposta de campanha). Só leitura, SECURITY INVOKER como antes.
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
            and i.due_date < (v_month_first + interval '1 month')::date), 0)
      )
      from public.eva_finance_installments i
      where i.empresa_id = p_empresa_id
        and i.status <> 'cancelled'
        and i.due_date < (v_month_first + interval '1 month')::date
        and (i.status in ('pending', 'overdue') or i.due_date >= v_month_first)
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
        'total', count(*),
        'warming', (
          select count(*) from public.chip_warmups w
          where w.empresa_id = p_empresa_id and lower(w.status) = 'warming'
        )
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
