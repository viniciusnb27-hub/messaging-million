-- Trem "vender" (frente venda, 06/11/2026): aceite do chat com fidelidade e multa, alerta de chip
-- sem agente receptivo, telefone completo no casamento de venda e painel de funil por campanha.
--
-- TUDO atrás de flags novas, criadas DESLIGADAS (por empresa; dono: Diretoria liga):
--   eva.chat_aceite_fidelidade   o texto do aceite no chat cita fidelidade de 12 meses e multa
--   eva.alerta_chip_sem_agente   registra mensagem de cliente em chip sem agente receptivo e
--                                alimenta o alerta de chips da Diretoria (eva.chip_owner_alerts)
--   eva.telefone_completo_venda  casa conversa e cliente pelo número completo normalizado
--   eva.funil_campanha           painel do funil por campanha (leitura, sem dado pessoal)
-- Com todas desligadas nada muda. Nenhum envio ao cliente, nenhuma chamada externa, nenhum
-- preço, nenhum dado pessoal novo. Migration só aditiva (create or replace de funções novas
-- ou redefinição com o corpo anterior mais o desvio atrás da flag).
begin;

-- dono: Diretoria da MobiMedical (Ederson) liga e desliga, por empresa, depois da revisão humana.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.chat_aceite_fidelidade', false),
       ('eva.alerta_chip_sem_agente', false),
       ('eva.telefone_completo_venda', false),
       ('eva.funil_campanha', false)
on conflict (flag_key) do nothing;

-- ── 1. Aceite do chat: flag lida pela Edge a cada turno ──────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê a flag por empresa em tabela private; só service_role
-- executa (a Edge process-message) e a função recusa outro papel. Devolve só um booleano.
create or replace function public.eva_whatsapp_chat_aceite_fidelidade(p_conversation_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_chat_denied' using errcode = '42501';
  end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  return v_empresa is not null
     and private.eva_patient_plan_flag(v_empresa, 'eva.chat_aceite_fidelidade');
end $$;
revoke all on function public.eva_whatsapp_chat_aceite_fidelidade(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_aceite_fidelidade(uuid) to service_role;

-- ── 2. Chip sem agente receptivo ─────────────────────────────────────────────────────────────
-- Uma linha por chip: quando a mensagem de um cliente chegou e nenhum agente receptivo podia
-- responder (process-message pula o job). Guarda contagem e horários; nenhum telefone, nome ou
-- texto de mensagem.
create table if not exists private.eva_chip_sem_agente (
  device_id uuid primary key references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  eventos integer not null default 1 check (eventos >= 1),
  last_conversation_id uuid
);
alter table private.eva_chip_sem_agente enable row level security;
revoke all on private.eva_chip_sem_agente from public, anon, authenticated, service_role;
drop policy if exists eva_chip_sem_agente_no_direct_access on private.eva_chip_sem_agente;
create policy eva_chip_sem_agente_no_direct_access
  on private.eva_chip_sem_agente for all to authenticated, anon
  using (false) with check (false);

-- SECURITY DEFINER (justificativa): grava em tabela private sem acesso do navegador; só
-- service_role executa (process-message). Com a flag da empresa desligada não grava nada.
create or replace function public.eva_chip_sem_agente_registrar(p_device_id uuid, p_conversation_id uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'eva_chip_sem_agente_service_role_required' using errcode = '42501';
  end if;
  select c.empresa_id into v_empresa
    from public.conversations c
   where c.id = p_conversation_id and c.device_id = p_device_id;
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.alerta_chip_sem_agente') then
    return false;
  end if;
  insert into private.eva_chip_sem_agente as t (device_id, empresa_id, last_conversation_id)
  values (p_device_id, v_empresa, p_conversation_id)
  on conflict (device_id) do update
     set eventos = case when t.last_seen_at < now() - interval '24 hours' then 1 else t.eventos + 1 end,
         first_seen_at = case when t.last_seen_at < now() - interval '24 hours' then now() else t.first_seen_at end,
         last_seen_at = now(),
         empresa_id = excluded.empresa_id,
         last_conversation_id = excluded.last_conversation_id;
  return true;
end $$;
revoke all on function public.eva_chip_sem_agente_registrar(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_chip_sem_agente_registrar(uuid, uuid) to service_role;

-- Sinais do alerta de chips (corpo de 20261027220000 + o sinal chip_sem_agente). O sinal vale
-- enquanto a última mensagem sem agente for de até 60 minutos atrás (config noAgentWindowMinutes
-- da flag eva.chip_owner_alerts); depois o ciclo marca "voltou ao normal".
-- SECURITY DEFINER (justificativa): lê devices, outbox e tabelas private sem acesso do navegador; só service_role executa.
create or replace function private.eva_chip_alert_signals(p_now timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_config jsonb;
  v_window interval;
  v_min integer;
  v_pct numeric;
  v_out jsonb := '[]'::jsonb;
  v_row record;
  v_noagent interval;
begin
  select coalesce(d.config, '{}'::jsonb) into v_config
    from private.eva_feature_flag_defaults d where d.flag_key = 'eva.chip_owner_alerts';
  v_config := coalesce(v_config, '{}'::jsonb);
  v_window := make_interval(mins => greatest(5, least(1440, coalesce((v_config->>'windowMinutes')::integer, 60))));
  v_min := greatest(1, coalesce((v_config->>'minMessages')::integer, 10));
  v_pct := greatest(1, least(100, coalesce((v_config->>'failRatePct')::numeric, 25)));

  v_noagent := make_interval(mins => greatest(5, least(1440, coalesce((v_config->>'noAgentWindowMinutes')::integer, 60))));

  for v_row in
    select d.id, coalesce(nullif(d.name, ''), 'Chip') as name,
           (d.status is distinct from 'connected'
            or (d.circuit_open_until is not null and d.circuit_open_until > p_now)) as down,
           coalesce(d.health_score, 1) as health,
           coalesce(o.total, 0) as total, coalesce(o.failed, 0) as failed
      from public.devices d
      join public.device_empresa_assignments a on a.device_id = d.id and a.released_at is null
      left join private.eva_chip_pool_members m on m.device_id = d.id
      left join lateral (
        select count(*)::integer as total,
               count(*) filter (where x.status = 'failed')::integer as failed
          from public.message_delivery_outbox x
         where x.device_id = d.id and x.created_at >= p_now - v_window
           and x.status in ('sent', 'delivery_unknown', 'failed')
      ) o on true
     where coalesce(m.stage, 'ativo') in ('ativo', 'rampa')
  loop
    if v_row.down then
      v_out := v_out || jsonb_build_object('key', 'chip_down:' || v_row.id,
        'label', 'Chip "' || v_row.name || '" caiu (desconectado ou pausado)');
    elsif (v_row.total >= v_min and v_row.failed * 100.0 / v_row.total >= v_pct) or v_row.health < 0.5 then
      v_out := v_out || jsonb_build_object('key', 'chip_failrate:' || v_row.id,
        'label', 'Chip "' || v_row.name || '" com muitas falhas de envio (possível bloqueio)');
    end if;
  end loop;
  -- Mensagem de cliente em chip sem agente receptivo (flag eva.alerta_chip_sem_agente, por empresa).
  for v_row in
    select d.id, coalesce(nullif(d.name, ''), 'Chip') as name
      from private.eva_chip_sem_agente e
      join public.devices d on d.id = e.device_id
     where e.last_seen_at >= p_now - v_noagent
       and private.eva_patient_plan_flag(e.empresa_id, 'eva.alerta_chip_sem_agente')
  loop
    v_out := v_out || jsonb_build_object('key', 'chip_sem_agente:' || v_row.id,
      'label', 'Chip "' || v_row.name || '" recebeu mensagem de cliente e não tem agente receptivo (cliente sem resposta)');
  end loop;
  return v_out;
end;
$$;
revoke all on function private.eva_chip_alert_signals(timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_alert_signals(timestamptz) to service_role;

-- ── 3. Telefone completo no casamento de venda ───────────────────────────────────────────────
-- Chave do número: só dígitos, com 55 na frente quando vem sem país, e nono dígito de celular
-- (mesmo critério do chat). Sem DDD ou fora de 12 a 13 dígitos: sem chave (nunca casa).
create or replace function private.eva_venda_phone_key(p_raw text)
returns text
language sql
immutable
set search_path = ''
as $$
  with d as (select regexp_replace(coalesce(p_raw, ''), '\D', '', 'g') as v),
       p as (select case when length(v) in (10, 11) then '55' || v else v end as v from d)
  select case when length(p.v) between 12 and 13 then private.eva_br_mobile_ninth_digit(p.v) end from p;
$$;
revoke all on function private.eva_venda_phone_key(text) from public, anon, authenticated;

-- Flag desligada: os 8 últimos dígitos, como sempre. Ligada: além disso, o número completo
-- normalizado precisa ser igual (dois DDDs com o mesmo final deixam de se confundir).
-- SECURITY DEFINER (justificativa): lê a flag por empresa em tabela private; sem GRANT, só as
-- funções de venda (definer) chamam.
create or replace function private.eva_venda_phone_match(p_empresa uuid, p_a text, p_b text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select right(regexp_replace(coalesce(p_a, ''), '\D', '', 'g'), 8)
         = right(regexp_replace(coalesce(p_b, ''), '\D', '', 'g'), 8)
     and (not private.eva_patient_plan_flag(p_empresa, 'eva.telefone_completo_venda')
          or (private.eva_venda_phone_key(p_a) is not null
              and private.eva_venda_phone_key(p_a) = private.eva_venda_phone_key(p_b)));
$$;
revoke all on function private.eva_venda_phone_match(uuid, text, text) from public, anon, authenticated;


-- Contexto do turno (corpo de 20261031140100): a cobrança aberta casa pelo número completo quando
-- a flag eva.telefone_completo_venda está ligada; desligada, os 8 últimos dígitos de sempre.
-- SECURITY DEFINER (justificativa): lê flags, status do cliente, consultas e cobranças em tabelas
-- private e financeiras; execute só para service_role e a função recusa outro papel. Não devolve
-- CPF, telefone, nome nem valores de cobrança.
create or replace function public.eva_venda_autonoma_context(p_conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v record;
  v_tail text;
  v_prices jsonb := null;
  v_hours numeric;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'venda_autonoma_denied' using errcode = '42501';
  end if;
  select c.id, c.empresa_id, c.contact_number into v
    from public.conversations c where c.id = p_conversation;
  if v.id is null or v.empresa_id is null
     or not private.eva_patient_plan_flag(v.empresa_id, 'eva.venda_autonoma_mei') then
    return null;
  end if;
  v_tail := right(regexp_replace(coalesce(v.contact_number, ''), '\D', '', 'g'), 8);

  -- Fala anterior do cliente (a atual já está gravada): base da retomada "sumiu e voltou".
  select extract(epoch from (now() - m.created_at)) / 3600 into v_hours
    from public.messages m
   where m.conversation_id = p_conversation and m.role = 'user'
   order by m.created_at desc offset 1 limit 1;

  -- Tabela única de preço de consulta (20261027200000), quando já existe neste banco.
  if to_regprocedure('public.eva_consultation_price_table()') is not null then
    execute 'select public.eva_consultation_price_table()' into v_prices;
  end if;

  return jsonb_build_object(
    'enabled', true,
    'client_status', private.eva_ad_lead_client_status(v.empresa_id, v.contact_number),
    'trial_used',
      private.eva_ad_lead_first_consultation_at(v.empresa_id, v.contact_number, '-infinity'::timestamptz) is not null,
    'portal_link_sent', exists (
      select 1 from public.messages m
       where m.conversation_id = p_conversation and m.role = 'assistant'
         and m.content like '%/entrada-clinica?challenge=%'),
    'pending_payment', length(v_tail) = 8 and exists (
      select 1
        from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id = pay.installment_id
        join public.eva_finance_contracts k on k.id = i.contract_id
        join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
       where pay.empresa_id = v.empresa_id and pay.status = 'pending'
         and i.status in ('pending', 'overdue')
         and pay.created_at > now() - interval '10 days'
         and private.eva_venda_phone_match(v.empresa_id, v.contact_number, cu.phone))
      -- Mantém a fonte de cobrança aberta de 20261109110001, que este corpo substitui.
      or (length(v_tail) = 8 and exists (
        select 1 from private.eva_finance_open_charges(v.empresa_id) oc
          join public.eva_finance_customers cu on cu.id = oc.customer_id and cu.empresa_id = v.empresa_id
         where oc.first_payment and oc.created_at > now() - interval '10 days'
           and private.eva_venda_phone_match(v.empresa_id, v.contact_number, cu.phone))),
    'hours_since_previous_user', case when v_hours is null then null else round(v_hours, 1) end,
    'consultation_prices', coalesce(v_prices, '[]'::jsonb));
end $$;
revoke all on function public.eva_venda_autonoma_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_venda_autonoma_context(uuid) to service_role;

-- Candidatos da venda autônoma (corpo de 20261031140200): conversa e cliente casam pelo número
-- completo quando a flag eva.telefone_completo_venda está ligada (boas-vindas e oferta do plano).
-- SECURITY DEFINER (justificativa): lê tabelas private (follow-up, flags, consultas, LSX) e
-- financeiras de todas as empresas; fica em private, execute só para service_role.
create or replace function private.eva_venda_autonoma_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  s record;
  v_local timestamp;
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  for s in select * from private.eva_followup_settings st where st.enabled loop
    continue when not private.eva_patient_plan_flag(s.empresa_id, 'eva.venda_autonoma_mei');
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < greatest(s.business_start, time '08:00')
      or v_local::time >= least(s.business_end, time '20:00');

    return query
    with raw as (
      -- Boas-vindas: 1ª parcela confirmada e acesso conferido na LSX (sincronização VERIFIED
      -- como PAGANTE, fora da degustação, depois do pagamento). Uma por contrato.
      select distinct on (k.id)
             'venda_welcome'::text as k, 1 as stp, k.id::text as subj, c.id as cid,
             pay.paid_at as anc, c.contact_name as nm
        from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id = pay.installment_id and i.installment_number = 1
        join public.eva_finance_contracts k on k.id = i.contract_id and k.source_lead_id is not null
        join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
        join public.conversations c
          on c.empresa_id = s.empresa_id
         and regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') <> ''
         and private.eva_venda_phone_match(s.empresa_id, c.contact_number, cu.phone)
       where pay.empresa_id = s.empresa_id and pay.status = 'confirmed'
         and pay.paid_at is not null and pay.paid_at > now() - interval '2 days'
         and k.status = 'active'
         and c.status = 'active' and not c.agent_paused and c.device_id is not null and c.archived_at is null
         and exists (
           select 1 from private.eva_clinic_financial_syncs fs
            where fs.empresa_id = s.empresa_id and fs.client_id = k.source_lead_id
              and fs.status = 'VERIFIED' and fs.updated_at >= pay.paid_at - interval '10 minutes'
              and fs.financial_state->>'financialStatus' = 'PAGANTE'
              and coalesce(fs.financial_state->>'billingMode', '') <> 'TRIAL'
           union all
           select 1 from private.eva_clinic_financial_reconciliations fr
            where fr.empresa_id = s.empresa_id and fr.client_id = k.source_lead_id
              and fr.status = 'VERIFIED' and fr.updated_at >= pay.paid_at - interval '10 minutes'
              and fr.financial_state->>'financialStatus' = 'PAGANTE'
              and coalesce(fr.financial_state->>'billingMode', '') <> 'TRIAL')
         and not private.eva_venda_chat_welcome_owned(c.id)
         and not exists (select 1 from private.eva_followup_touches t
                          where t.touch_kind = 'venda_welcome' and t.subject_ref = k.id::text)
       order by k.id, c.last_message_at desc nulls last
    ), offer as (
      -- Oferta do plano: primeira consulta concluída há 2 h a 3 dias, ainda sem plano
      -- (degustação, oportunidade ou sem status). Lead de anúncio fica com o ad_lead_plan_offer.
      select distinct on (c.id)
             'venda_plan_offer'::text as k, 1 as stp, c.id::text as subj, c.id as cid,
             r.ended_at as anc, c.contact_name as nm
        from private.eva_clinic_consultation_terminal_receipts r
        join public.crm_leads l on l.id = r.client_id
        join public.conversations c
          on c.empresa_id = s.empresa_id
         and length(right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8)) = 8
         and private.eva_venda_phone_match(s.empresa_id, c.contact_number, l.contact_number)
       where r.empresa_id = s.empresa_id and r.status = 'FINISHED'
         and r.ended_at > now() - interval '3 days' and r.ended_at < now() - interval '2 hours'
         and c.status = 'active' and not c.agent_paused and c.device_id is not null and c.archived_at is null
         and coalesce(c.last_message_at, c.created_at) > now() - interval '10 days'
         and coalesce(private.eva_ad_lead_client_status(s.empresa_id, c.contact_number), '')
             in ('', 'DEGUSTACAO', 'OPORTUNIDADE')
         and not exists (select 1 from public.eva_ad_lead_openings o where o.conversation_id = c.id)
         and not exists (select 1 from private.eva_followup_touches t
                          where t.touch_kind = 'venda_plan_offer' and t.subject_ref = c.id::text)
         and (select count(*) from private.eva_followup_touches t
               where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                 and t.created_at > now() - interval '30 days') < s.max_touches
         and not exists (select 1 from private.eva_followup_touches t
                          where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                            and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
       order by c.id, r.ended_at
    )
    select u.k, u.stp, u.subj, s.empresa_id, u.cid, u.anc, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(u.nm, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(u.nm, ' ', 1)) end,
             'link', '')
      from (select * from raw union all select * from offer) u
      cross join lateral (select t.body from private.eva_followup_templates t
                           where t.touch_kind = u.k and t.step_no = u.stp and t.active
                             and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                           order by t.empresa_id nulls last limit 1) tpl
     order by u.anc
     limit v_limit;
  end loop;
end $$;
revoke all on function private.eva_venda_autonoma_candidates(integer) from public, anon, authenticated;
grant execute on function private.eva_venda_autonoma_candidates(integer) to service_role;

-- ── 4. Painel de funil por campanha (flag eva.funil_campanha) ─────────────────────────────────
-- Do gasto ao pago, por campanha Meta: gasto, cliques no link, visitas ao site, cliques no
-- WhatsApp, leads, PIX gerado, pago e CAC. Só contagens e valores agregados: nenhum nome, CPF,
-- telefone, e-mail ou id de pessoa. Reaproveita o que já existe: campanhas e gasto de
-- eva_meta_ads_objects/eva_meta_ads_insights_daily (eva-meta-ads), origem do lead de
-- crm_lead_origins (mesma regra de eva_roas_report: utm_campaign ou campaign_id, canal
-- ANUNCIO_META), contratos/parcelas/pagamentos do financeiro e o funil anônimo do site
-- (private.eva_site_funnel_events). Dado que não existe fica NULO (a tela mostra "sem medição"):
--   gasto e cliques: nulos se a campanha não tem insight no período;
--   visitas e cliques no WhatsApp: nulos se o site não gravou nenhum evento no período;
--   CAC: nulo sem gasto ou sem pagamento (gasto Meta da campanha ÷ pagantes; sem custo de IA).
-- Um lead conta uma vez; "pago" = lead com pagamento confirmado e não estornado.
-- SECURITY DEFINER (justificativa): lê o funil anônimo do site, que é tabela private sem GRANT;
-- exige gestor da empresa (a mesma regra do relatório de anúncios) e a flag ligada.
create or replace function public.eva_funil_campanha_report(p_empresa_id uuid, p_start date, p_end date)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_access jsonb;
  v_from timestamptz;
  v_to timestamptz;
  v_site_total bigint;
  v_result jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 then
    raise exception 'eva_funil_campanha_invalid_input' using errcode = '22023';
  end if;
  v_access := public.eva_meta_ads_access(p_empresa_id);
  if not coalesce((v_access->>'manager')::boolean, false) then
    raise exception 'eva_funil_campanha_access_denied' using errcode = '42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.funil_campanha') then
    return jsonb_build_object('enabled', false);
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';
  select count(*) into v_site_total
    from private.eva_site_funnel_events e where e.created_at >= v_from and e.created_at < v_to;

  with camps as (
    select o.object_id, o.name,
           count(*) over (partition by lower(coalesce(o.name, ''))) as same_name
      from public.eva_meta_ads_objects o
     where o.empresa_id = p_empresa_id and o.level = 'campaign'
  ), ins as (
    select i.object_id, sum(i.spend_cents) as spend_cents, sum(i.clicks) as clicks,
           sum(i.link_clicks) as link_clicks
      from public.eva_meta_ads_insights_daily i
     where i.empresa_id = p_empresa_id and i.level = 'campaign'
       and i.insight_date between p_start and p_end
     group by 1
  ), lead_base as (
    select l.id as lead_id,
           lower(coalesce(nullif(o.attribution->>'utm_campaign', ''), o.campaign_id::text, '')) as campaign_key
      from public.crm_leads l
      left join lateral (
        select x.source, x.attribution, x.campaign_id
          from public.crm_lead_origins x
         where x.lead_id = l.id
         order by x.first_seen_at asc nulls last, x.created_at asc
         limit 1
      ) o on true
     where l.empresa_id = p_empresa_id and l.created_at >= v_from and l.created_at < v_to
       and upper(coalesce(nullif(o.attribution->>'channel', ''), nullif(o.source, ''), 'NAO_INFORMADO'))
           = 'ANUNCIO_META'
  ), lead_stage as (
    select b.campaign_key, count(*) as leads,
           count(*) filter (where exists (
             select 1 from public.eva_finance_contracts c
               join public.eva_finance_installments i on i.contract_id = c.id and i.empresa_id = c.empresa_id
              where c.empresa_id = p_empresa_id and c.source_lead_id = b.lead_id
                and i.external_charge_id is not null)) as pix,
           count(*) filter (where exists (
             select 1 from public.eva_finance_contracts c
               join public.eva_finance_installments i on i.contract_id = c.id and i.empresa_id = c.empresa_id
               join public.eva_finance_payments p on p.installment_id = i.id
              where c.empresa_id = p_empresa_id and c.source_lead_id = b.lead_id
                and p.status = 'confirmed' and p.reversed_at is null)) as paid
      from lead_base b
     group by 1
  ), site as (
    select lower(e.utm_campaign) as k,
           count(distinct e.visit_id) filter (where e.event = 'page_view') as visits,
           count(distinct e.visit_id) filter (where e.event = 'whatsapp_click') as wa
      from private.eva_site_funnel_events e
     where e.created_at >= v_from and e.created_at < v_to and e.utm_campaign is not null
     group by 1
  ), m_stage as (
    select c.object_id, sum(s.leads) as leads, sum(s.pix) as pix, sum(s.paid) as paid
      from camps c
      join lead_stage s
        on s.campaign_key = lower(c.object_id)
        or (c.same_name = 1 and s.campaign_key <> '' and s.campaign_key = lower(coalesce(c.name, '')))
     group by 1
  ), m_site as (
    select c.object_id, sum(s.visits) as visits, sum(s.wa) as wa
      from camps c
      join site s
        on s.k = lower(c.object_id)
        or (c.same_name = 1 and s.k = lower(coalesce(c.name, '')))
     group by 1
  ), rows as (
    select c.object_id, c.name, i.object_id is not null as has_spend,
           i.spend_cents, i.clicks, i.link_clicks,
           ms.visits, ms.wa, coalesce(st.leads, 0) as leads, coalesce(st.pix, 0) as pix,
           coalesce(st.paid, 0) as paid
      from camps c
      left join ins i on i.object_id = c.object_id
      left join m_stage st on st.object_id = c.object_id
      left join m_site ms on ms.object_id = c.object_id
     where i.object_id is not null or st.object_id is not null or ms.object_id is not null
  ), totals as (
    select (select sum(i.spend_cents) from ins i) as spend_cents,
           (select sum(i.link_clicks) from ins i) as link_clicks,
           (select count(*) from ins) as campaigns_with_spend,
           (select sum(s.leads) from lead_stage s) as leads,
           (select sum(s.pix) from lead_stage s) as pix,
           (select sum(s.paid) from lead_stage s) as paid
  )
  select jsonb_build_object(
    'enabled', true,
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'measured', jsonb_build_object(
      'site', v_site_total > 0,
      'spend', (select campaigns_with_spend from totals) > 0),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.object_id, 'name', r.name,
        'spend_cents', r.spend_cents,
        'link_clicks', r.link_clicks,
        'visits', case when v_site_total > 0 then coalesce(r.visits, 0) end,
        'whatsapp_clicks', case when v_site_total > 0 then coalesce(r.wa, 0) end,
        'leads', r.leads, 'pix_generated', r.pix, 'paid', r.paid,
        'cac_cents', case when coalesce(r.spend_cents, 0) > 0 and r.paid > 0
                          then round(r.spend_cents::numeric / r.paid) end
      ) order by coalesce(r.spend_cents, 0) desc, r.object_id) from rows r), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'spend_cents', t.spend_cents,
        'link_clicks', t.link_clicks,
        'visits', case when v_site_total > 0 then
          (select count(distinct e.visit_id) from private.eva_site_funnel_events e
            where e.created_at >= v_from and e.created_at < v_to and e.event = 'page_view') end,
        'whatsapp_clicks', case when v_site_total > 0 then
          (select count(distinct e.visit_id) from private.eva_site_funnel_events e
            where e.created_at >= v_from and e.created_at < v_to and e.event = 'whatsapp_click') end,
        'leads', coalesce(t.leads, 0), 'pix_generated', coalesce(t.pix, 0), 'paid', coalesce(t.paid, 0),
        'cac_cents', case when coalesce(t.spend_cents, 0) > 0 and coalesce(t.paid, 0) > 0
                          then round(t.spend_cents::numeric / t.paid) end
      ) from totals t),
    'generated_at', now())
    into v_result;
  return v_result;
end $$;
revoke all on function public.eva_funil_campanha_report(uuid, date, date) from public, anon;
grant execute on function public.eva_funil_campanha_report(uuid, date, date) to authenticated;

commit;
