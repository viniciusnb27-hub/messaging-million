-- Noite N1 (27/10): follow-up de quem não respondeu, recuperação de pagamento e lembrete de
-- cadastro. O motor (20261025190400 e seguintes) já existe e nasce desligado; esta migration
-- só fecha o que faltava para ligar com segurança:
--   1. janela de envio travada entre 8h e 20h (RPC do dono + portão de envio);
--   2. teto de toques por chip por dia (settings.max_per_chip_day) e capacidade do grupo de
--      chips, conferidos pela RPC eva_followup_send_gate ANTES de reservar o toque;
--   3. recuperação de pagamento em dois passos: 30 min (já existia) e lembrete em 24 h
--      (settings.payment_reminder_minutes), com texto próprio.
-- Nada é enviado aqui: nenhuma mensagem, chamada externa ou flag ligada.

-- ── 1. Janela 8h–20h ─────────────────────────────────────────────────────────────────────
-- A janela é imposta em três lugares: na RPC do dono (erro followup_window_8_20), no portão de
-- envio e no lembrete de pagamento (ambos usam greatest/least com 8h e 20h, mesmo que a
-- configuração da empresa seja mais larga). Não há constraint na tabela para não quebrar a
-- configuração já gravada; a configuração padrão (9h às 19h) já está dentro dos limites.
alter table private.eva_followup_settings
  add column if not exists max_per_chip_day integer not null default 30
    check (max_per_chip_day between 0 and 1000),
  add column if not exists payment_reminder_minutes integer not null default 1440
    check (payment_reminder_minutes between 60 and 1800);

-- SECURITY DEFINER (justificativa): grava em private.eva_followup_settings, sem acesso da API; a função confere a permissão do dono (eva_patient_principal_assert) e execute só para authenticated.
create or replace function public.eva_followup_settings_set(
  p_empresa uuid, p_enabled boolean, p_max_touches integer default null,
  p_business_start time default null, p_business_end time default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if (p_business_start is not null and p_business_start < time '08:00')
     or (p_business_end is not null and p_business_end > time '20:00') then
    raise exception 'followup_window_8_20' using errcode = '22023';
  end if;
  insert into private.eva_followup_settings (empresa_id) values (p_empresa) on conflict do nothing;
  update private.eva_followup_settings
     set enabled = coalesce(p_enabled, enabled),
         max_touches = coalesce(p_max_touches, max_touches),
         business_start = coalesce(p_business_start, business_start),
         business_end = coalesce(p_business_end, business_end),
         updated_at = now()
   where empresa_id = p_empresa;
  return jsonb_build_object('ok', true, 'externalEffects', false);
end $$;
revoke all on function public.eva_followup_settings_set(uuid, boolean, integer, time, time)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_settings_set(uuid, boolean, integer, time, time)
  to authenticated;

-- ── 2. Portão de envio: janela, teto por chip e capacidade do grupo ─────────────────────
-- Chamado pela Edge Function ANTES de reservar o toque. Se negar, o toque não é reservado e
-- volta a ser candidato no próximo ciclo (não gasta o passo). Falha de leitura = não envia.
-- SECURITY DEFINER (justificativa): lê tabelas private (settings, toques) e a capacidade do chip; execute só para service_role e a função recusa outro papel.
create or replace function public.eva_followup_send_gate(p_conversation uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_empresa uuid;
  v_device uuid;
  s private.eva_followup_settings;
  v_local timestamp;
  v_day_start timestamptz;
  v_sent integer;
  v_capacity jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  select c.empresa_id, c.device_id into v_empresa, v_device
    from public.conversations c where c.id = p_conversation;
  if v_empresa is null or v_device is null then
    return jsonb_build_object('allowed', false, 'reason', 'conversation_unavailable');
  end if;
  select * into s from private.eva_followup_settings st where st.empresa_id = v_empresa;
  if not found or not s.enabled then
    return jsonb_build_object('allowed', false, 'reason', 'disabled');
  end if;
  v_local := now() at time zone s.timezone;
  if not (extract(isodow from v_local)::integer = any (s.business_days)) then
    return jsonb_build_object('allowed', false, 'reason', 'outside_days');
  end if;
  -- Os limites 8h–20h valem mesmo se a configuração da empresa for mais larga.
  if v_local::time < greatest(s.business_start, time '08:00')
     or v_local::time >= least(s.business_end, time '20:00') then
    return jsonb_build_object('allowed', false, 'reason', 'outside_window');
  end if;
  v_day_start := v_local::date::timestamp at time zone s.timezone;
  select count(*) into v_sent
    from private.eva_followup_touches t
    join public.conversations c on c.id = t.conversation_id
   where c.device_id = v_device and t.status in ('CLAIMED', 'SENT') and t.created_at >= v_day_start;
  if v_sent >= s.max_per_chip_day then
    return jsonb_build_object('allowed', false, 'reason', 'chip_daily_limit');
  end if;
  v_capacity := private.eva_chip_pool_capacity(v_device, now());
  if coalesce((v_capacity->>'inPool')::boolean, false)
     and coalesce((v_capacity#>>'{remaining,reply}')::integer, 0) <= 0 then
    return jsonb_build_object('allowed', false, 'reason', 'chip_pool_capacity');
  end if;
  return jsonb_build_object('allowed', true);
end $$;
revoke all on function public.eva_followup_send_gate(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_send_gate(uuid) to service_role;

-- ── 3. Recuperação de pagamento: lembrete em 24 h ───────────────────────────────────────
insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body) values
  (null, 'payment_abandoned', 2, 'Oi{{nome}}! Passando para lembrar do seu link de pagamento: {{link}}. Se o PIX deu algum problema, me conta que eu resolvo. Se não quiser mais mensagens, responda SAIR.')
on conflict (empresa_id, touch_kind, step_no) do nothing;

-- Passo 2 do payment_abandoned: o passo 1 (30 min) continua na função bruta. O passo 2 só sai
-- se o passo 1 já foi tentado há mais de 6 h (nunca os dois no mesmo ciclo) e a cobrança segue
-- pendente. Mesmas barreiras de conversa, intervalo mínimo e teto de toques do passo 1.
-- SECURITY DEFINER (justificativa): lê tabelas private e financeiras de todas as empresas; fica em private, execute só para service_role.
create or replace function private.eva_followup_payment_reminders(p_limit integer default 50)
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
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < greatest(s.business_start, time '08:00')
      or v_local::time >= least(s.business_end, time '20:00');

    return query
    select 'payment_abandoned'::text, 2, pay.id::text, s.empresa_id, c.id, pay.created_at, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(c.contact_name, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(c.contact_name, ' ', 1)) end,
             'link', coalesce(pay.payment_url, ''))
    from public.eva_finance_payments pay
    join public.eva_finance_installments i on i.id = pay.installment_id
    join public.eva_finance_contracts k on k.id = i.contract_id
    join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
    join public.conversations c
      on c.empresa_id = s.empresa_id
     and regexp_replace(c.contact_number, '\D', '', 'g') = regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g')
     and regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') <> ''
    cross join lateral (select t.body from private.eva_followup_templates t
                         where t.touch_kind = 'payment_abandoned' and t.step_no = 2 and t.active
                           and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                         order by t.empresa_id nulls last limit 1) tpl
    where pay.empresa_id = s.empresa_id and pay.status = 'pending' and pay.payment_url is not null
      and i.status in ('pending', 'overdue')
      and pay.created_at < now() - make_interval(mins => s.payment_reminder_minutes)
      and pay.created_at > now() - interval '2 days'
      and c.status = 'active' and not c.agent_paused and c.device_id is not null
      and c.archived_at is null and coalesce(c.last_message_at, c.created_at) > now() - interval '10 days'
      and exists (select 1 from private.eva_followup_touches t1
                   where t1.touch_kind = 'payment_abandoned' and t1.step_no = 1
                     and t1.subject_ref = pay.id::text and t1.created_at < now() - interval '6 hours')
      and not exists (select 1 from private.eva_followup_touches t2
                       where t2.touch_kind = 'payment_abandoned' and t2.step_no = 2
                         and t2.subject_ref = pay.id::text)
      and (select count(*) from private.eva_followup_touches t
            where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
              and t.created_at > now() - interval '30 days') < s.max_touches
      and not exists (select 1 from private.eva_followup_touches t
                       where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                         and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
    order by pay.created_at
    limit v_limit;
  end loop;
end $$;
revoke all on function private.eva_followup_payment_reminders(integer) from public, anon, authenticated;
grant execute on function private.eva_followup_payment_reminders(integer) to service_role;

-- A pública (mesma assinatura) junta a bruta com o lembrete e descarta os bloqueados
-- (descadastro, preferência "não quero", cliente cancelado).
-- SECURITY DEFINER (justificativa): chama a fonte bruta em private e lê conversas de todas as empresas; execute só para service_role e a função recusa outro papel.
create or replace function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  return query
  select u.touch_kind, u.step_no, u.subject_ref, u.tenant_id, u.conv_id,
         u.anchor_ts, u.body_template, u.vars
  from (
    select raw.touch_kind, raw.step_no, raw.subject_ref, raw.tenant_id, raw.conv_id,
           raw.anchor_ts, raw.body_template, raw.vars
      from private.eva_followup_candidates_raw(least(v_limit * 3, 200)) as raw
    union all
    select rem.touch_kind, rem.step_no, rem.subject_ref, rem.tenant_id, rem.conv_id,
           rem.anchor_ts, rem.body_template, rem.vars
      from private.eva_followup_payment_reminders(least(v_limit * 3, 200)) as rem
  ) u
  join public.conversations conversation_row on conversation_row.id = u.conv_id
  where not private.eva_contact_whatsapp_blocked(u.tenant_id, conversation_row.contact_number)
  order by u.anchor_ts
  limit v_limit;
end $$;
revoke all on function public.eva_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_followup_candidates(integer) to service_role;
