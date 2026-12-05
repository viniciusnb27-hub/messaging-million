-- dono: Ederson
-- Custo por venda por canal: disparo e e-mail passam a ter origem de lead e custo de canal.
--
-- Hoje o lead que responde a um disparo (ou clica num e-mail) cai em NAO_INFORMADO e o ROAS
-- não conhece o custo de chip nem de e-mail. Esta migration:
-- * grava crm_lead_origins com canal DISPARO (primeira resposta do lead numa conversa criada
--   por campanha de disparo) ou EMAIL (clique no e-mail, pela RPC chamada pelo resend-webhook).
--   Idempotente: external_id = <campanha>:<lead>, e a chave única da tabela barra a repetição.
--   Atrás da flag eva.origem_canal_disparo_email (nasce DESLIGADA; desligada, nada é gravado);
-- * private.eva_channel_costs: custo mensal de chip (DISPARO) e de e-mail (EMAIL) por empresa,
--   digitado pela Diretoria em eva_channel_costs_set (C-Level ou admin da empresa);
-- * eva_roas_report: mesma assinatura e mesmos campos; acrescenta channel_cost_cents por linha
--   (custo do canal no período, proporcional aos dias de cada mês e rateado pelas vendas do
--   canal; sem venda, pelos leads) e o CAC passa a somar anúncio + IA + custo do canal.
--   Continua SECURITY INVOKER; o custo é lido por um helper DEFINER que confere o acesso.
--
-- Só aditiva. Não liga flag, não chama provedor, não envia mensagem.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.origem_canal_disparo_email', false)
on conflict (flag_key) do nothing;

-- Custo mensal do canal (um valor por empresa, canal e mês).
create table private.eva_channel_costs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  channel text not null check (channel in ('DISPARO', 'EMAIL')),
  period_month date not null check (period_month = date_trunc('month', period_month)::date),
  cost_cents bigint not null check (cost_cents >= 0),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (empresa_id, channel, period_month)
);
alter table private.eva_channel_costs enable row level security;
create policy eva_channel_costs_manager_select on private.eva_channel_costs
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on private.eva_channel_costs
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on private.eva_channel_costs from public, anon, authenticated;
grant all on private.eva_channel_costs to service_role;

-- Setter da Diretoria: C-Level dono ou admin ativo da empresa. O mês é normalizado para o dia 1.
-- SECURITY DEFINER (justificativa): grava em private.eva_channel_costs, que o usuário não acessa; confere C-Level ou admin da empresa.
create function public.eva_channel_costs_set(
  p_empresa_id uuid,
  p_channel text,
  p_period_month date,
  p_cost_cents bigint
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_channel text := upper(btrim(coalesce(p_channel, '')));
  v_month date;
begin
  if v_actor is null or p_empresa_id is null
     or not (private.eva_profile_is_active(v_actor) and (private.eva_is_c_level_owner(v_actor) or exists (
       select 1 from public.crm_empresa_members m
        where m.empresa_id = p_empresa_id and m.user_id = v_actor and m.active and m.role = 'admin'))) then
    raise exception 'channel_costs_forbidden' using errcode = '42501';
  end if;
  if v_channel not in ('DISPARO', 'EMAIL') or p_period_month is null
     or p_cost_cents is null or p_cost_cents < 0 then
    raise exception 'channel_costs_invalid_input' using errcode = '22023';
  end if;
  v_month := date_trunc('month', p_period_month)::date;
  insert into private.eva_channel_costs as t (empresa_id, channel, period_month, cost_cents, updated_by)
  values (p_empresa_id, v_channel, v_month, p_cost_cents, v_actor)
  on conflict (empresa_id, channel, period_month)
  do update set cost_cents = excluded.cost_cents, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('empresa_id', p_empresa_id, 'channel', v_channel,
    'period_month', v_month, 'cost_cents', p_cost_cents);
end;
$$;
revoke all on function public.eva_channel_costs_set(uuid, text, date, bigint) from public, anon;
grant execute on function public.eva_channel_costs_set(uuid, text, date, bigint) to authenticated, service_role;

-- Custo do canal dentro do período: cada mês entra proporcional aos dias que caem no período.
-- DEFINER porque a tabela é privada e o authenticated não tem USAGE no schema private; só devolve valor a quem gerencia a empresa (mesma checagem da policy da tabela).
-- SECURITY DEFINER (justificativa): lê private.eva_channel_costs, que o usuário não acessa; só leitura; devolve 0 a quem não gerencia a empresa (private.crm_can_manage_empresa, a mesma da policy da tabela).
create function public.eva_channel_cost_in_period(
  p_empresa_id uuid, p_channel text, p_start date, p_end date
) returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select case when private.crm_can_manage_empresa(p_empresa_id) then coalesce(round(sum(
           c.cost_cents::numeric
           * ((least(p_end, (c.period_month + interval '1 month')::date - 1)
               - greatest(p_start, c.period_month) + 1))
           / ((c.period_month + interval '1 month')::date - c.period_month)
         )), 0)::bigint else 0 end
    from private.eva_channel_costs c
   where c.empresa_id = p_empresa_id and c.channel = p_channel
     and c.period_month <= p_end
     and (c.period_month + interval '1 month')::date - 1 >= p_start
$$;
revoke all on function public.eva_channel_cost_in_period(uuid, text, date, date)
  from public, anon;
grant execute on function public.eva_channel_cost_in_period(uuid, text, date, date)
  to authenticated, service_role;

-- Grava a origem do lead (primeira só: a chave única empresa+fonte+external_id barra repetição).
-- SECURITY DEFINER (justificativa): grava crm_lead_origins a partir de gatilho e RPC de serviço, sem depender do papel de quem chama; sem GRANT.
create function private.eva_origin_register(
  p_empresa_id uuid, p_lead_id uuid, p_source text, p_channel text, p_campaign_id uuid
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  insert into public.crm_lead_origins (empresa_id, lead_id, source, external_id, campaign_id, attribution)
  values (p_empresa_id, p_lead_id, p_source, p_campaign_id::text || ':' || p_lead_id::text, p_campaign_id,
          jsonb_build_object('channel', p_channel, 'campaign_id', p_campaign_id))
  on conflict (empresa_id, source, external_id) do nothing;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke all on function private.eva_origin_register(uuid, uuid, text, text, uuid)
  from public, anon, authenticated, service_role;

-- Primeira resposta do lead (role user) numa conversa criada por campanha de disparo.
-- SECURITY DEFINER (justificativa): gatilho de messages grava a origem do lead com o papel do dono da função, não do remetente; sem GRANT.
create function private.eva_origin_from_first_reply() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  c record;
  v_lead uuid;
begin
  select cv.empresa_id, cv.campaign_id, cv.blast_contact_id into c
    from public.conversations cv where cv.id = new.conversation_id;
  if c.campaign_id is null or c.empresa_id is null then return null; end if;
  if not coalesce(private.eva_patient_plan_flag(c.empresa_id, 'eva.origem_canal_disparo_email'), false) then
    return null;
  end if;
  if exists (select 1 from public.messages m
              where m.conversation_id = new.conversation_id and m.role = 'user' and m.id <> new.id) then
    return null;
  end if;
  select l.id into v_lead from public.crm_leads l
   where l.conversation_id = new.conversation_id and l.empresa_id = c.empresa_id
   order by l.created_at limit 1;
  if v_lead is null and c.blast_contact_id is not null then
    select l.id into v_lead
      from public.blast_contacts bc
      join public.crm_leads l on l.id = bc.lead_id and l.empresa_id = c.empresa_id
     where bc.id = c.blast_contact_id;
  end if;
  if v_lead is null then return null; end if;
  perform private.eva_origin_register(c.empresa_id, v_lead, 'disparo', 'DISPARO', c.campaign_id);
  return null;
exception when others then
  -- Atribuição nunca pode derrubar a gravação da mensagem.
  raise warning 'eva_origin_from_first_reply: %', sqlerrm;
  return null;
end;
$$;
revoke all on function private.eva_origin_from_first_reply() from public, anon, authenticated, service_role;

create trigger eva_origin_from_first_reply after insert on public.messages
  for each row when (new.role = 'user') execute function private.eva_origin_from_first_reply();

-- Clique no e-mail (resend-webhook, service_role): lead pelo destinatário da campanha; sem
-- vínculo, pelo e-mail principal do lead dentro da empresa da campanha.
-- SECURITY DEFINER (justificativa): chamada só pelo resend-webhook (service_role) para gravar a origem do lead; confere o papel.
create function public.eva_origin_register_email_click(
  p_campaign_id uuid, p_recipient_id uuid, p_email text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  v_lead uuid;
  v_email text := lower(btrim(coalesce(p_email, '')));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_campaign_id is null then
    return jsonb_build_object('registered', false, 'reason', 'campaign_required');
  end if;
  select ec.empresa_id into v_empresa from public.email_campaigns ec where ec.id = p_campaign_id;
  if v_empresa is null then
    return jsonb_build_object('registered', false, 'reason', 'campaign_not_found');
  end if;
  if not coalesce(private.eva_patient_plan_flag(v_empresa, 'eva.origem_canal_disparo_email'), false) then
    return jsonb_build_object('registered', false, 'reason', 'disabled');
  end if;
  if p_recipient_id is not null then
    select r.lead_id into v_lead from public.email_campaign_recipients r
     where r.id = p_recipient_id and r.campaign_id = p_campaign_id;
  end if;
  if v_lead is null and v_email <> '' then
    select l.id into v_lead from public.crm_leads l
     where l.empresa_id = v_empresa and lower(l.primary_email) = v_email
     order by l.created_at limit 1;
  end if;
  if v_lead is null then
    return jsonb_build_object('registered', false, 'reason', 'lead_not_found');
  end if;
  return jsonb_build_object('registered',
    private.eva_origin_register(v_empresa, v_lead, 'email', 'EMAIL', p_campaign_id));
end;
$$;
revoke all on function public.eva_origin_register_email_click(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.eva_origin_register_email_click(uuid, uuid, text) to service_role;

-- eva_roas_report: corpo da 20261026742000 + custo do canal (campo novo channel_cost_cents).
create or replace function public.eva_roas_report(
  p_empresa_id uuid,
  p_start date,
  p_end date,
  p_usd_brl numeric default 5.50
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_rows jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 or p_usd_brl is null or p_usd_brl <= 0 then
    raise exception 'eva_roas_invalid_input' using errcode = '22023';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';

  with lead_base as (
    select l.id as lead_id, l.conversation_id,
           upper(coalesce(nullif(o.attribution->>'channel', ''), nullif(o.source, ''), 'NAO_INFORMADO')) as channel,
           coalesce(nullif(o.attribution->>'utm_campaign', ''), o.campaign_id::text, '') as campaign_key,
           coalesce(nullif(o.attribution->>'cost_center', ''), '') as cost_center
      from public.crm_leads l
      left join lateral (
        select x.source, x.attribution, x.campaign_id
          from public.crm_lead_origins x
         where x.lead_id = l.id
         order by x.first_seen_at asc nulls last, x.created_at asc
         limit 1
      ) o on true
     where l.empresa_id = p_empresa_id and l.created_at >= v_from and l.created_at < v_to
  ), contracts as (
    select b.lead_id, c.id as contract_id, c.monthly_amount_cents, c.fidelity_months
      from lead_base b
      join public.eva_finance_contracts c
        on c.source_lead_id = b.lead_id and c.empresa_id = p_empresa_id
  ), paid as (
    select c.lead_id, sum(p.amount_cents) as revenue_cents
      from contracts c
      join public.eva_finance_installments i on i.contract_id = c.contract_id
      join public.eva_finance_payments p on p.installment_id = i.id
     where p.status = 'confirmed' and p.reversed_at is null
     group by c.lead_id
  ), ai as (
    select b.lead_id, sum(u.estimated_cost_usd) as usd
      from lead_base b
      join public.ai_llm_usage u on u.conversation_id = b.conversation_id and u.empresa_id = p_empresa_id
     where b.conversation_id is not null
     group by b.lead_id
  ), funnel as (
    select b.channel, b.campaign_key, b.cost_center,
           count(*) as leads,
           count(*) filter (where b.conversation_id is not null) as conversations,
           count(*) filter (where exists (select 1 from contracts c where c.lead_id = b.lead_id)) as signups,
           count(*) filter (where pd.revenue_cents is not null) as sales,
           coalesce(sum(pd.revenue_cents), 0) as revenue_cents,
           coalesce(sum(a.usd), 0) as ai_usd,
           avg((select avg(c.monthly_amount_cents) from contracts c where c.lead_id = b.lead_id))
             filter (where pd.revenue_cents is not null) as avg_monthly_cents,
           avg((select avg(c.fidelity_months) from contracts c where c.lead_id = b.lead_id))
             filter (where pd.revenue_cents is not null) as avg_fidelity_months
      from lead_base b
      left join paid pd on pd.lead_id = b.lead_id
      left join ai a on a.lead_id = b.lead_id
     group by 1, 2, 3
  ), spend as (
    select s.channel, s.campaign_key, s.cost_center,
           sum(s.amount_cents) as spend_cents,
           max(s.campaign_name) as campaign_name
      from public.eva_ads_spend_daily s
     where s.empresa_id = p_empresa_id and s.spend_date between p_start and p_end
       -- Gasto lançado à mão não soma com o importado do mesmo canal e dia: a API manda.
       and not (s.source = 'manual' and exists (
         select 1 from public.eva_ads_spend_daily a
          where a.empresa_id = s.empresa_id and a.spend_date = s.spend_date
            and a.channel = s.channel and a.source <> 'manual'))
     group by 1, 2, 3
  ), merged0 as (
    select coalesce(f.channel, s.channel) as channel,
           coalesce(f.campaign_key, s.campaign_key) as campaign_key,
           coalesce(f.cost_center, s.cost_center) as cost_center,
           s.campaign_name,
           coalesce(s.spend_cents, 0)::bigint as spend_cents,
           coalesce(f.leads, 0)::bigint as leads,
           coalesce(f.conversations, 0)::bigint as conversations,
           coalesce(f.signups, 0)::bigint as signups,
           coalesce(f.sales, 0)::bigint as sales,
           coalesce(f.revenue_cents, 0)::bigint as revenue_cents,
           round(coalesce(f.ai_usd, 0) * p_usd_brl * 100)::bigint as ai_cost_cents,
           f.avg_monthly_cents, f.avg_fidelity_months
      from funnel f
      full join spend s
        on s.channel = f.channel and s.campaign_key = f.campaign_key and s.cost_center = f.cost_center
  ), chan_cost as (
    select ch.channel, public.eva_channel_cost_in_period(p_empresa_id, ch.channel, p_start, p_end) as cost_cents
      from (values ('DISPARO'), ('EMAIL')) ch(channel)
  ), merged as (
    select m.channel, m.campaign_key, m.cost_center, m.campaign_name, m.spend_cents, m.leads,
           m.conversations, m.signups, m.sales, m.revenue_cents, m.ai_cost_cents,
           m.avg_monthly_cents, m.avg_fidelity_months
      from merged0 m
    union all
    -- Canal com custo e sem nenhuma linha no período ainda aparece, para o custo não sumir.
    select cc.channel, '', '', null, 0, 0, 0, 0, 0, 0, 0, null, null
      from chan_cost cc
     where cc.cost_cents > 0 and not exists (select 1 from merged0 m where m.channel = cc.channel)
  ), chan_tot as (
    select m.channel, sum(m.sales) as sales, sum(m.leads) as leads, count(*) as n
      from merged m group by 1
  ), final as (
    select m.*,
           coalesce(round(cc.cost_cents * case
             when t.sales > 0 then m.sales::numeric / t.sales
             when t.leads > 0 then m.leads::numeric / t.leads
             else 1.0 / t.n end), 0)::bigint as channel_cost_cents
      from merged m
      join chan_tot t on t.channel = m.channel
      left join chan_cost cc on cc.channel = m.channel
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'channel', m.channel,
      'campaign_key', m.campaign_key,
      'campaign_name', m.campaign_name,
      'cost_center', m.cost_center,
      'spend_cents', m.spend_cents,
      'leads', m.leads,
      'conversations', m.conversations,
      'trials', null,
      'signups', m.signups,
      'sales', m.sales,
      'revenue_cents', m.revenue_cents,
      'ai_cost_cents', m.ai_cost_cents,
      'channel_cost_cents', m.channel_cost_cents,
      'cpl_cents', case when m.leads > 0 and m.spend_cents > 0 then round(m.spend_cents::numeric / m.leads) end,
      'cac_cents', case when m.sales > 0 and (m.spend_cents + m.ai_cost_cents + m.channel_cost_cents) > 0
                        then round((m.spend_cents + m.ai_cost_cents + m.channel_cost_cents)::numeric / m.sales) end,
      'roas', case when m.spend_cents > 0 then round(m.revenue_cents::numeric / m.spend_cents, 2) end,
      'ltv_estimated_cents', case when m.sales > 0 and m.avg_monthly_cents is not null
                                  then round(m.avg_monthly_cents * coalesce(m.avg_fidelity_months, 12)) end
    ) order by m.spend_cents desc, m.revenue_cents desc, m.channel, m.campaign_key), '[]'::jsonb)
    into v_rows
    from final m;

  return jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'usd_brl', p_usd_brl,
    'rows', v_rows
  );
end;
$$;
revoke all on function public.eva_roas_report(uuid,date,date,numeric) from public, anon;
grant execute on function public.eva_roas_report(uuid,date,date,numeric) to authenticated, service_role;

commit;
