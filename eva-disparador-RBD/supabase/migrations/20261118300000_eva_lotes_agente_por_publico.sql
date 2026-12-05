-- Frente E do trem de Públicos (10/11/2026): lotes escolhem o agente pelo público e têm teto de 1.000.
-- Com a flag eva.agentes_publicos ligada, o lote N+1 recebe o agente de private.eva_agent_resolve('venda',
-- porte do segmento, cnae) e grava lote_publico_id; com a flag desligada nada muda (clona o agente).
-- A leitura da tela passa a trazer público, agente e o tamanho do lote. Só CREATE OR REPLACE (aditivo);
-- mantém SECURITY DEFINER, search_path fixo e os mesmos GRANTs das funções originais.
-- Depende da migration da frente A (eva_publicos, lote_publico_id, eva_agent_resolve).
begin;

-- SECURITY DEFINER (justificativa): igual à função original; o agendador (service_role) gera o lote N+1 e chama private.eva_agent_resolve; GRANT fechado.
create or replace function private.eva_campanhas_lotes_advance(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  s public.blast_lote_series;
  v_lot record;
  v_tpl uuid;
  v_next uuid;
  v_reason text;
  v_code text;
  v_result text;
  v_started integer := 0;
  v_blocked integer := 0;
  v_done integer := 0;
  v_paused integer := 0;
  v_resumed integer := 0;
  v_generated integer := 0;
  v_invalid integer := 0;
  v_res jsonb;
  v_agent uuid;
  v_publico uuid;
  v_porte text;
  v_cnae text;
begin
  -- a) Regras do dono sobre o lote em andamento.
  for s in
    select * from public.blast_lote_series
     where status = 'running' and not blocked and segmento in ('mei', 'restaurante')
     order by updated_at limit greatest(1, least(coalesce(p_limit, 50), 200)) for update skip locked
  loop
    continue when not private.eva_chips_flag(s.empresa_id, 'eva.campanhas_lotes_sequencia');
    if not private.eva_lote_actor_valid(s.empresa_id, s.updated_by) then
      perform private.eva_lote_pause_invalid(s);
      v_invalid := v_invalid + 1;
      continue;
    end if;
    select l.campaign_id, l.status, l.pause_code into v_lot
      from private.eva_campanha_lotes l
     where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade and l.segmento = s.segmento
       and (l.status = 'running' or (l.status = 'paused'
            and l.pause_code in ('lote_janela', 'lote_proporcao', 'lote_ddd')))
     order by l.numero limit 1;
    continue when v_lot.campaign_id is null;
    v_reason := private.eva_lote_gate_reason(v_lot.campaign_id, s.empresa_id, s.uf, s.cidade, s.segmento);
    if v_reason is not null then
      if v_lot.status = 'running' then
        v_code := case when v_reason = 'fora_da_janela' then 'lote_janela'
                       when v_reason = 'proporcao' then 'lote_proporcao' else 'lote_ddd' end;
        update public.blast_campaigns set status = 'paused', pause_code = v_code
         where id = v_lot.campaign_id and status::text = 'running';
        v_paused := v_paused + 1;
      end if;
      update public.blast_lote_series set last_block = v_reason, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is distinct from v_reason;
    else
      if v_lot.status = 'paused' then
        perform private.eva_lote_resume(v_lot.campaign_id, v_lot.pause_code <> 'lote_proporcao');
        v_resumed := v_resumed + 1;
      end if;
      update public.blast_lote_series set last_block = null, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is not null and last_block <> 'aguardando_contatos';
    end if;
  end loop;

  -- b) Sequência de lotes.
  for s in
    select * from public.blast_lote_series
     where status = 'running' and not blocked
     order by updated_at limit greatest(1, least(coalesce(p_limit, 50), 200)) for update skip locked
  loop
    continue when not private.eva_chips_flag(s.empresa_id, 'eva.campanhas_lotes_sequencia');
    if not private.eva_lote_actor_valid(s.empresa_id, s.updated_by) then
      perform private.eva_lote_pause_invalid(s);
      v_invalid := v_invalid + 1;
      continue;
    end if;
    -- Lote ainda em andamento, pausado ou com erro: não avança.
    continue when exists (
      select 1 from private.eva_campanha_lotes l
       where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
         and l.segmento = s.segmento and l.status not in ('pending', 'completed'));
    select l.campaign_id into v_next from private.eva_campanha_lotes l
     where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
       and l.segmento = s.segmento and l.status = 'pending'
     order by l.numero limit 1;
    if v_next is null then
      -- Todos concluídos: gera o lote N+1 a partir do último (mesmo agente, chips e travas).
      select l.campaign_id into v_tpl from private.eva_campanha_lotes l
       where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
         and l.segmento = s.segmento
       order by l.numero desc limit 1;
      continue when v_tpl is null;
      -- Públicos (flag eva.agentes_publicos): o agente do lote novo vem da EVA pelo público do segmento.
      -- Flag desligada ou sem agente: mantém o comportamento atual (clona o agente do lote anterior).
      v_agent := null; v_publico := null;
      if private.eva_chips_flag(s.empresa_id, 'eva.agentes_publicos') then
        v_porte := case s.segmento when 'mei' then 'mei' else 'empresa' end;
        v_cnae := case s.segmento when 'restaurante' then '5611201' else '' end;
        v_res := private.eva_agent_resolve(s.empresa_id, 'venda', v_porte, v_cnae);
        if v_res ->> 'source' in ('publico', 'herdado', 'padrao') then
          v_agent := nullif(v_res ->> 'agent_id', '')::uuid;
          v_publico := nullif(v_res ->> 'publico_id', '')::uuid;
        end if;
      end if;
      insert into public.blast_campaigns (user_id, empresa_id, agent_id, device_id, name, status, channel,
        interval_seconds, batch_size, approval_status, approved_at, approved_by, product_key,
        offered_product, send_window_start, send_window_end, send_weekdays, send_timezone,
        warmup_enabled, warmup_mode, warmup_maturation_hours, warmup_daily_cap,
        warmup_min_interval_seconds, warmup_max_interval_seconds, dispatch_lane, queue_kernel_enabled,
        lgpd_legal_basis, lgpd_contact_origin_note, lgpd_declared_at, lgpd_declared_by,
        lote_uf, lote_cidade, lote_segmento, lote_numero, lote_publico_id)
      select t.user_id, t.empresa_id, coalesce(v_agent, t.agent_id), t.device_id,
             s.uf || ' · ' || s.cidade || ' · ' || case s.segmento when 'mei' then 'MEI'
               when 'b2b' then 'B2B' else 'Restaurante' end || ' · Lote '
               || lpad((k.numero + 1)::text, 2, '0'),
             'pending', t.channel, t.interval_seconds, t.batch_size, t.approval_status, t.approved_at,
             t.approved_by, t.product_key, t.offered_product, t.send_window_start, t.send_window_end,
             t.send_weekdays, t.send_timezone, t.warmup_enabled, t.warmup_mode,
             t.warmup_maturation_hours, t.warmup_daily_cap, t.warmup_min_interval_seconds,
             t.warmup_max_interval_seconds, t.dispatch_lane, t.queue_kernel_enabled,
             t.lgpd_legal_basis, t.lgpd_contact_origin_note, t.lgpd_declared_at, t.lgpd_declared_by,
             s.uf, s.cidade, s.segmento, k.numero + 1, v_publico
        from public.blast_campaigns t
        join private.eva_campanha_lotes k on k.campaign_id = t.id
       where t.id = v_tpl
      returning id into v_next;
      v_generated := v_generated + 1;
    end if;
    v_result := private.eva_lote_start(v_next, s.updated_by,
      'Sequência: próximo lote de ' || s.uf || ' ' || s.cidade || ' ' || s.segmento);
    if v_result = 'started' then
      update public.blast_lote_series set last_advance_at = now(), last_block = null, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento;
      v_started := v_started + 1;
    elsif v_result = 'nothing_pending' then
      -- Lote gerado e ainda sem contatos: espera a busca no Cofre (tela da Diretoria aberta).
      update public.blast_lote_series set last_block = 'aguardando_contatos', updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is distinct from 'aguardando_contatos';
    else
      update public.blast_lote_series set last_block = left(regexp_replace(v_result, '^blocked:', ''), 120), updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento;
      v_blocked := v_blocked + 1;
    end if;
  end loop;
  return jsonb_build_object('started', v_started, 'blocked', v_blocked, 'completedSeries', v_done,
    'paused', v_paused, 'resumed', v_resumed, 'generated', v_generated, 'invalidOwner', v_invalid);
end $$;
revoke all on function private.eva_campanhas_lotes_advance(integer) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): igual à função original; lê lotes, público e agente de tabelas de private para a tela e confere o membro da empresa dentro; GRANT só authenticated.
create or replace function public.eva_campanhas_lotes_overview(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := auth.uid();
  v_can boolean;
begin
  if v_user is null or p_empresa_id is null
     or not coalesce(private.eva_has_capability(p_empresa_id, 'integrations.read', v_user), false) then
    raise exception 'campanhas_lotes_access_denied' using errcode = '42501';
  end if;
  v_can := coalesce(private.eva_profile_is_active(v_user), false)
    and coalesce(private.eva_is_c_level_owner(v_user), false)
    and coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, v_user)), false);
  return jsonb_build_object(
    'sequenceEnabled', private.eva_chips_flag(p_empresa_id, 'eva.campanhas_lotes_sequencia'),
    'canControl', v_can,
    'publicosEnabled', private.eva_chips_flag(p_empresa_id, 'eva.agentes_publicos'),
    'loteTamanho', case when private.eva_chips_flag(p_empresa_id, 'eva.agentes_publicos') then 1000 else 5000 end,
    'series', coalesce((select jsonb_agg(jsonb_build_object('uf', s.uf, 'cidade', s.cidade,
        'segmento', s.segmento, 'status', s.status, 'blocked', s.blocked, 'lastBlock', s.last_block)
        order by s.uf, s.cidade, s.segmento)
      from public.blast_lote_series s where s.empresa_id = p_empresa_id), '[]'::jsonb),
    'cidades', coalesce((select jsonb_agg(jsonb_build_object('uf', c.uf, 'cidade', c.cidade,
        'ddd', c.ddd, 'chipOk', c.ddd is not null and exists (
          select 1 from private.eva_campanha_lotes l
           where l.empresa_id = p_empresa_id and l.uf = c.uf and l.cidade = c.cidade
             and private.eva_lote_has_ddd_chip(l.campaign_id, c.ddd)))
        order by c.uf, c.cidade)
      from (select distinct l.uf, l.cidade, private.eva_lote_cidade_ddd(l.uf, l.cidade) as ddd
              from private.eva_campanha_lotes l where l.empresa_id = p_empresa_id) c), '[]'::jsonb),
    'lotes', coalesce((select jsonb_agg(jsonb_build_object('id', l.campaign_id, 'uf', l.uf,
        'cidade', l.cidade, 'segmento', l.segmento, 'numero', l.numero, 'name', l.name,
        'status', l.status, 'total', n.total, 'pending', n.pending, 'sent', n.sent,
        'replied', n.replied, 'failed', n.failed,
        'fillPending', l.status = 'pending' and n.total = 0 and l.numero > 1,
        'unmarked', n.unmarked,
        'publicoNome', pub.nome, 'agentName', ag.name,
        'optouts', case when l.status = 'pending' then 0
                        else private.eva_campaign_optouts_since(l.campaign_id, null) end)
        order by l.uf, l.cidade, l.segmento, l.numero)
      from private.eva_campanha_lotes l
      cross join lateral (
        select count(*)::integer as total,
               (count(*) filter (where c.status::text in ('pending', 'processing')))::integer as pending,
               (count(*) filter (where c.status::text in ('sent', 'replied')))::integer as sent,
               (count(*) filter (where c.status::text = 'replied'))::integer as replied,
               (count(*) filter (where c.status::text = 'error'))::integer as failed,
               (count(*) filter (where c.status::text in ('sent', 'replied')
                                   and c.offered_marked_at is null))::integer as unmarked
          from public.blast_contacts c where c.campaign_id = l.campaign_id) n
      left join public.blast_campaigns bc on bc.id = l.campaign_id
      left join public.eva_publicos pub on pub.id = bc.lote_publico_id
      left join public.agents ag on ag.id = bc.agent_id
     where l.empresa_id = p_empresa_id), '[]'::jsonb));
end $$;
revoke all on function public.eva_campanhas_lotes_overview(uuid) from public, anon;
grant execute on function public.eva_campanhas_lotes_overview(uuid) to authenticated;


commit;
