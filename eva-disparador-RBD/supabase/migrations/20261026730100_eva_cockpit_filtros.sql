-- Cockpit da Diretoria com os filtros padrão: período, produto, canal e dono (rodada final, frente 15).
--
-- Antes: o Cockpit só olhava "hoje / semana / mês" e os últimos 7 dias do funil, sem filtro. Agora
-- aceita, todos opcionais:
--   * p_period_start / p_period_end (datas de São Paulo, até 366 dias): janela do funil e o novo
--     total "no período". Sem eles, os últimos 7 dias como antes;
--   * p_product_id: produto do contrato (contrato.product_id, ou o produto da oferta quando o
--     contrato ainda não o guarda, a mesma regra do BI) e product_key da campanha;
--   * p_channel / p_owner_kind: canal e dono do lead de origem (public.eva_lead_attribution,
--     a mesma tabela dos painéis de Clientes). Venda sem lead de origem conta como
--     NAO_INFORMADO / EVA_INTERNO.
-- Sem nenhum filtro o resultado é igual ao da 20261026730000. Continua SECURITY INVOKER: a RLS de
-- cada tabela vale para quem chama. Nada aqui grava, chama provedor ou liga flag.
--
-- A assinatura muda (uuid -> uuid + 5 parâmetros com padrão): a antiga sai para não ficar
-- ambígua; chamar só com p_empresa_id continua funcionando.
begin;

drop function if exists public.eva_cockpit_snapshot(uuid);

create function public.eva_cockpit_snapshot(
  p_empresa_id uuid,
  p_period_start date default null,
  p_period_end date default null,
  p_product_id uuid default null,
  p_channel text default null,
  p_owner_kind text default null
)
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
  v_from date;
  v_to date;
  v_day_start timestamptz;
  v_week_start timestamptz;
  v_month_start timestamptz;
  v_funnel_start timestamptz;
  v_funnel_end timestamptz;
  v_channel text := nullif(pg_catalog.btrim(coalesce(p_channel, '')), '');
  v_owner text := nullif(pg_catalog.btrim(coalesce(p_owner_kind, '')), '');
  v_filtered boolean;
  v_product_code text;
  v_result jsonb;
begin
  if p_empresa_id is null then
    raise exception 'eva_cockpit_empresa_required' using errcode = '22023';
  end if;

  v_from := coalesce(p_period_start, v_today - 6);
  v_to := coalesce(p_period_end, v_today);
  if v_to < v_from or v_to - v_from > 366 then
    raise exception 'eva_cockpit_period_invalid' using errcode = '22023';
  end if;
  v_filtered := p_product_id is not null or v_channel is not null or v_owner is not null;
  if p_product_id is not null then
    select pr.code into v_product_code from public.eva_products pr where pr.id = p_product_id;
  end if;

  v_day_start := v_today::timestamp at time zone v_tz;
  v_week_start := date_trunc('week', v_today::timestamp) at time zone v_tz;
  v_month_start := v_month_first::timestamp at time zone v_tz;
  v_funnel_start := v_from::timestamp at time zone v_tz;
  v_funnel_end := (v_to + 1)::timestamp at time zone v_tz;

  with ctr as (
    -- Contratos da empresa que passam nos filtros de produto, canal e dono.
    select c.id, c.status
    from public.eva_finance_contracts c
    left join public.eva_finance_offers o on o.id = c.offer_id
    left join public.eva_lead_attribution a on a.lead_id = c.source_lead_id and a.empresa_id = c.empresa_id
    where c.empresa_id = p_empresa_id
      and (p_product_id is null
        or coalesce(c.product_id, nullif(c.commercial_snapshot #>> '{offer,sale_product_id}', '')::uuid, o.sale_product_id) = p_product_id)
      and (v_channel is null or coalesce(a.channel, 'NAO_INFORMADO') = v_channel)
      and (v_owner is null or coalesce(a.owner_kind, 'EVA_INTERNO') = v_owner)
  ),
  pay as (
    select p.amount_cents, p.paid_at
    from public.eva_finance_payments p
    left join public.eva_finance_installments i on i.id = p.installment_id
    left join ctr on ctr.id = i.contract_id
    where p.empresa_id = p_empresa_id
      and p.status = 'confirmed'
      and p.paid_at >= least(v_month_start, v_week_start, v_funnel_start)
      and (not v_filtered or ctr.id is not null)
  ),
  inst as (
    select i.amount_cents, i.status, i.due_date, i.contract_id, i.external_charge_id, i.created_at, ctr.status as contract_status
    from public.eva_finance_installments i
    left join ctr on ctr.id = i.contract_id
    where i.empresa_id = p_empresa_id
      and (not v_filtered or ctr.id is not null)
  ),
  camp as (
    -- Contatos de campanha da janela; canal e dono vêm do lead do contato.
    select c.status as contact_status, c.lead_id
    from public.blast_contacts c
    join public.blast_campaigns k on k.id = c.campaign_id
    left join public.eva_lead_attribution a on a.lead_id = c.lead_id and a.empresa_id = k.empresa_id
    where k.empresa_id = p_empresa_id
      and c.sent_at >= v_funnel_start and c.sent_at < v_funnel_end
      and (p_product_id is null or k.product_key = v_product_code)
      and (v_channel is null or coalesce(a.channel, 'NAO_INFORMADO') = v_channel)
      and (v_owner is null or coalesce(a.owner_kind, 'EVA_INTERNO') = v_owner)
  )
  select jsonb_build_object(
    'generated_at', v_now,
    'filters', jsonb_build_object(
      'period_start', v_from, 'period_end', v_to,
      'product_id', p_product_id, 'channel', v_channel, 'owner_kind', v_owner),
    'sales', (
      select jsonb_build_object(
        'today_cents', coalesce(sum(amount_cents) filter (where paid_at >= v_day_start), 0),
        'week_cents', coalesce(sum(amount_cents) filter (where paid_at >= v_week_start), 0),
        'month_cents', coalesce(sum(amount_cents) filter (where paid_at >= v_month_start), 0),
        'today_count', count(*) filter (where paid_at >= v_day_start),
        'week_count', count(*) filter (where paid_at >= v_week_start),
        'month_count', count(*) filter (where paid_at >= v_month_start),
        'period_cents', coalesce(sum(amount_cents) filter (where paid_at >= v_funnel_start and paid_at < v_funnel_end), 0),
        'period_count', count(*) filter (where paid_at >= v_funnel_start and paid_at < v_funnel_end)
      )
      from pay
    ),
    'funnel', jsonb_build_object(
      'days', (v_to - v_from + 1),
      'sent', (select count(*) from camp where contact_status in ('sent', 'replied')),
      'replied', (select count(*) from camp where contact_status = 'replied'),
      'signups', (
        select count(*)
        from public.crm_leads l
        left join public.eva_lead_attribution a on a.lead_id = l.id and a.empresa_id = l.empresa_id
        where l.empresa_id = p_empresa_id
          and l.created_at >= v_funnel_start and l.created_at < v_funnel_end
          and (
            l.routing_source = 'campaign_qualified_reply'
            or exists (
              select 1
              from public.blast_contacts c
              join public.blast_campaigns k on k.id = c.campaign_id
              where c.lead_id = l.id and k.empresa_id = p_empresa_id
                and (p_product_id is null or k.product_key = v_product_code)
            )
          )
          and (v_channel is null or coalesce(a.channel, 'NAO_INFORMADO') = v_channel)
          and (v_owner is null or coalesce(a.owner_kind, 'EVA_INTERNO') = v_owner)
      ),
      'pix_generated', (
        select count(*) from inst
        where external_charge_id is not null
          and created_at >= v_funnel_start and created_at < v_funnel_end
      ),
      'pix_paid', (
        select count(*) from pay where paid_at >= v_funnel_start and paid_at < v_funnel_end
      )
    ),
    'recurring', (
      select jsonb_build_object(
        'month_cents', coalesce(sum(amount_cents), 0),
        'active_contracts', count(distinct contract_id)
      )
      from inst
      where contract_status = 'active'
        and status <> 'cancelled'
        and due_date >= v_month_first
        and due_date < (v_month_first + interval '1 month')::date
    ),
    'delinquency', (
      select jsonb_build_object(
        'overdue_count', count(*) filter (where status in ('pending', 'overdue') and due_date < v_today),
        'overdue_cents', coalesce(sum(amount_cents) filter (where status in ('pending', 'overdue') and due_date < v_today), 0),
        'billed_month_cents', coalesce(sum(amount_cents) filter (
          where status <> 'cancelled' and due_date >= v_month_first
            and due_date < (v_month_first + interval '1 month')::date), 0),
        'billed_to_date_cents', coalesce(sum(amount_cents) filter (
          where status <> 'cancelled' and due_date <= v_today), 0)
      )
      from inst
      where status <> 'cancelled'
        and due_date < (v_month_first + interval '1 month')::date
        and (status in ('pending', 'overdue') or due_date >= v_month_first)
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
          and (p_product_id is null or k.product_key = v_product_code)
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

revoke all on function public.eva_cockpit_snapshot(uuid, date, date, uuid, text, text) from public, anon;
grant execute on function public.eva_cockpit_snapshot(uuid, date, date, uuid, text, text) to authenticated;

comment on function public.eva_cockpit_snapshot(uuid, date, date, uuid, text, text) is
  'Read-only owner cockpit snapshot (sales, funnel, recurring, delinquency, chips, campaigns, approvals) with the standard Diretoria filters: period, product, channel, owner. SECURITY INVOKER: RLS of each table applies.';

notify pgrst, 'reload schema';
commit;
