-- Passagem do site para o portal (#996): clique duplo e abandono (28/10, Trem 42, frente 3).
--
-- (a) Clique duplo: pedir a passagem de novo revogava a anterior na hora, e quem clicou duas
--     vezes ficava com o link da primeira aba morto. Agora a emissão só revoga as passagens do
--     lead emitidas há 60 s ou mais; as emitidas há menos de 60 s e ainda não usadas seguem
--     valendo (as duas valem até o uso de uma). Ao trocar uma passagem, a troca revoga as outras
--     vivas do mesmo lead (e apaga nome e telefone delas).
--     A troca passa a pegar o mesmo lock por lead da emissão, antes do lock da linha, na mesma
--     ordem nas duas funções (sem deadlock).
-- (b) Abandono: passagem vencida, não usada nem revogada, de lead sem cadastro concluído vira o
--     evento registration.handoff_expired em public.eva_event_ledger (aggregate 'client' = lead,
--     mesmo padrão do registration.completed). Quem gera é public.eva_portal_handoff_abandono_tick,
--     idempotente (marca a linha), chamada pelo job eva-portal-handoff-abandono do scheduler, que
--     nasce DESLIGADO (EVA_PORTAL_HANDOFF_ABANDONO_WORKER_ENABLED=false) e, além do gate, só age
--     por empresa com a flag eva.portal_handoff_abandono, DESLIGADA. Um evento por lead a cada
--     24 h. O follow-up (touch_kind 'signup_incomplete') NÃO envia nada aqui: o evento só fica
--     disponível para o Flow. Payload só com ids, sem nome nem telefone.
--
-- Aditiva: duas colunas novas e anuláveis, create or replace das duas RPCs (mesma assinatura,
-- mesmo dono e mesmos GRANTs), uma função nova só do service role e uma flag desligada.
--
-- SECURITY DEFINER (justificativa): igual às RPCs da 20261031150000. O tick lê e marca
-- private.eva_portal_handoffs (sem GRANT a ninguém) e grava no ledger; exige service_role.
begin;

-- dono: Diretoria (Ederson); liga pela flag eva.portal_handoff_abandono (por empresa) depois de decidir o follow-up de cadastro incompleto.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.portal_handoff_abandono',
  false,
  jsonb_build_object(
    'description', 'Gera o evento registration.handoff_expired quando a passagem do site para o portal vence sem cadastro concluído. Não envia mensagem.',
    'release', 'eva_trem_42_20261028'
  )
)
on conflict (flag_key) do nothing;

alter table private.eva_portal_handoffs
  add column if not exists abandonment_checked_at timestamptz,
  add column if not exists abandonment_event_id uuid;
create index if not exists eva_portal_handoffs_abandonment_idx on private.eva_portal_handoffs(expires_at)
  where abandonment_checked_at is null and redeemed_at is null and revoked_at is null;

-- (a1) Emissão: só revoga as com 60 s ou mais.
create or replace function public.eva_portal_handoff_issue(
  p_empresa_id uuid, p_lead_id uuid, p_token_sha256 text, p_display_name text, p_phone text
) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text := regexp_replace(btrim(coalesce(p_display_name, '')), '\s+', ' ', 'g');
  v_phone text := coalesce(p_phone, '');
  v_now timestamptz := clock_timestamp();
  v_expires timestamptz;
begin
  v_expires := v_now + interval '30 minutes';
  if auth.role() is distinct from 'service_role' then
    raise exception 'portal_handoff_denied' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_lead_id is null
    or coalesce(p_token_sha256, '') !~ '^[0-9a-f]{64}$'
    or char_length(v_name) not between 3 and 160
    or v_phone !~ '^55[1-9]{2}9[0-9]{8}$' then
    return jsonb_build_object('issued', false, 'reason', 'INVALID_INPUT');
  end if;
  if not exists (select 1 from public.crm_leads l where l.id = p_lead_id and l.empresa_id = p_empresa_id)
    or not exists (select 1 from public.eva_clinic_product_config c
      where c.empresa_id = p_empresa_id and c.provider_key = 'MOBIMEDICAL' and c.enabled) then
    return jsonb_build_object('issued', false, 'reason', 'NOT_ELIGIBLE');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-portal-handoff:' || p_lead_id::text, 0));
  -- Clique duplo: as emitidas há menos de 60 s (vivas, não usadas) seguem valendo. As mais
  -- antigas do lead são revogadas (e perdem nome e telefone).
  update private.eva_portal_handoffs
     set revoked_at = v_now, scrubbed_at = v_now, display_name = null, phone = null
   where lead_id = p_lead_id and scrubbed_at is null and created_at <= v_now - interval '60 seconds';
  perform private.eva_portal_handoff_purge();
  insert into private.eva_portal_handoffs(token_sha256, empresa_id, lead_id, display_name, phone, created_at, expires_at)
  values (p_token_sha256, p_empresa_id, p_lead_id, v_name, v_phone, v_now, v_expires);
  return jsonb_build_object('issued', true, 'expiresAt', v_expires);
end;
$$;

revoke all on function public.eva_portal_handoff_issue(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_portal_handoff_issue(uuid, uuid, text, text, text) to service_role;

-- (a2) Troca: usar uma revoga as outras vivas do lead.
create or replace function public.eva_portal_handoff_redeem(p_token_sha256 text, p_ip_hash text)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  h private.eva_portal_handoffs;
  v_count integer;
  v_lead uuid;
  v_now timestamptz := clock_timestamp();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'portal_handoff_denied' using errcode = '42501';
  end if;
  if coalesce(p_ip_hash, '') !~ '^[0-9a-f]{64}$' or coalesce(p_token_sha256, '') !~ '^[0-9a-f]{64}$' then
    return '{}'::jsonb;
  end if;
  perform private.eva_portal_handoff_purge();
  insert into private.eva_portal_handoff_redeem_budgets as b(ip_hash, window_started_at, request_count, updated_at)
  values (p_ip_hash, v_now, 1, v_now)
  on conflict (ip_hash) do update
    set window_started_at = case when b.window_started_at <= v_now - interval '10 minutes' then v_now
          else b.window_started_at end,
        request_count = case when b.window_started_at <= v_now - interval '10 minutes' then 1
          else least(b.request_count + 1, 31) end,
        updated_at = v_now
  returning request_count into v_count;
  if v_count > 30 then return '{}'::jsonb; end if;

  -- Mesma ordem da emissão: lock do lead, depois a linha.
  select x.lead_id into v_lead from private.eva_portal_handoffs x where x.token_sha256 = p_token_sha256;
  if v_lead is null then return '{}'::jsonb; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-portal-handoff:' || v_lead::text, 0));
  select * into h from private.eva_portal_handoffs where token_sha256 = p_token_sha256 for update;
  if h.id is null then return '{}'::jsonb; end if;
  if h.redeem_attempts >= 5 or h.scrubbed_at is not null or h.redeemed_at is not null
    or h.revoked_at is not null or h.expires_at <= v_now then
    update private.eva_portal_handoffs set redeem_attempts = least(redeem_attempts + 1, 5) where id = h.id;
    return '{}'::jsonb;
  end if;
  update private.eva_portal_handoffs
     set redeem_attempts = least(redeem_attempts + 1, 5), redeemed_at = v_now, scrubbed_at = v_now,
         display_name = null, phone = null
   where id = h.id;
  -- Usou uma: as outras vivas do mesmo lead deixam de valer.
  update private.eva_portal_handoffs
     set revoked_at = v_now, scrubbed_at = v_now, display_name = null, phone = null
   where lead_id = h.lead_id and id <> h.id and scrubbed_at is null;
  return jsonb_build_object('fullName', h.display_name, 'phone', h.phone);
end;
$$;

revoke all on function public.eva_portal_handoff_redeem(text, text) from public, anon, authenticated;
grant execute on function public.eva_portal_handoff_redeem(text, text) to service_role;

-- (b) Abandono: um evento por passagem vencida sem cadastro, idempotente.
create function public.eva_portal_handoff_abandono_tick(p_limit integer default 100)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  r record;
  v_now timestamptz := clock_timestamp();
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
  v_event uuid;
  v_product uuid;
  v_checked integer := 0;
  v_emitted integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'portal_handoff_denied' using errcode = '42501';
  end if;
  for r in
    select h.id, h.empresa_id, h.lead_id
      from private.eva_portal_handoffs h
     where h.abandonment_checked_at is null and h.redeemed_at is null and h.revoked_at is null
       and h.expires_at < v_now and h.expires_at > v_now - interval '2 days'
       and private.eva_chips_flag(h.empresa_id, 'eva.portal_handoff_abandono')
     order by h.expires_at
     limit v_limit
     for update of h skip locked
  loop
    begin
      v_event := null;
      -- Cadastro já concluído (ou conta já ligada ao lead): não é abandono.
      -- Já houve evento deste lead nas últimas 24 h (clique duplo, nova tentativa): só marca.
      if not exists (select 1 from private.eva_portal_registration_conversions c where c.client_id = r.lead_id)
        and not exists (select 1 from public.eva_client_auth_links a
          where a.client_id = r.lead_id and a.empresa_id = r.empresa_id and a.status = 'ACTIVE')
        and not exists (select 1 from public.eva_event_ledger e
          where e.empresa_id = r.empresa_id and e.aggregate_type = 'client' and e.aggregate_id = r.lead_id
            and e.event_type = 'registration.handoff_expired' and e.occurred_at > v_now - interval '24 hours') then
        select c.product_id into v_product from public.eva_clinic_product_config c
         where c.empresa_id = r.empresa_id and c.provider_key = 'MOBIMEDICAL' and c.enabled
         order by c.created_at limit 1;
        v_event := gen_random_uuid();
        insert into public.eva_event_ledger(id, empresa_id, product_id, aggregate_type, aggregate_id, event_type,
          reason_code, payload)
        values (v_event, r.empresa_id, v_product, 'client', r.lead_id, 'registration.handoff_expired',
          'CLINIC_OPERATION',
          jsonb_build_object('empresa_id', r.empresa_id, 'client_id', r.lead_id, 'lead_id', r.lead_id,
            'handoff_id', r.id, 'actor', 'SYSTEM', 'source', 'portal_handoff'));
        v_emitted := v_emitted + 1;
      end if;
      update private.eva_portal_handoffs
         set abandonment_checked_at = v_now, abandonment_event_id = v_event
       where id = r.id;
      v_checked := v_checked + 1;
    exception when others then
      raise warning 'portal_handoff_abandono_failed: %', sqlstate;
    end;
  end loop;
  return jsonb_build_object('checked', v_checked, 'emitted', v_emitted);
end;
$$;
revoke all on function public.eva_portal_handoff_abandono_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_portal_handoff_abandono_tick(integer) to service_role;

notify pgrst, 'reload schema';
commit;
