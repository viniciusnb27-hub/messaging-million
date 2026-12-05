-- Trem Vendas MVP · G2: alerta do escopo de resposta da IA em campanha.
-- Quando o escopo (private.eva_whatsapp_agent_reply_scopes) vence ou esgota max_attempts, a reserva
-- em eva_reserve_whatsapp_agent_reply_scope devolve false, a entrega falha com
-- "reactive_reply_scope_denied" e a IA fica muda sem erro visível. Esta migration só avisa o C-level.
-- Três motivos, cada um uma vez por escopo (idempotente):
--   vence_em_breve: escopo ativo vence em menos de config.horas_antes horas (padrão 24).
--   tentativas: escopo usou config.pct_tentativas % (padrão 80) ou mais de max_attempts.
--   sem_escopo: job de resposta de cliente (últimas 24 h) sem nenhum escopo válido para o chip/agente/rota.
--     O descarte em si não é gravado com código próprio (agent_message_jobs.error_category é genérico),
--     então o motivo é derivado: job pendente/falho com route_kind e sem escopo válido. Uma vez por dia.
-- Só campanhas ativas (blast_campaigns.status = 'running'); escopo de chip (spontaneous_inbound) conta
-- quando a empresa tem campanha ativa. O aviso só entra na fila private.eva_sistema_alertas_whatsapp e só
-- com eva.alertas_clevel_whatsapp ligada. Aditiva. Não aplicar em produção sem o dono pedir.
begin;

-- dono: Ederson liga e desliga pela central de Ajustes (eva.alerta_escopo_resposta; config horas_antes e pct_tentativas).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.alerta_escopo_resposta', false,
  jsonb_build_object('horas_antes', 24, 'pct_tentativas', 80,
    'note', 'Desligado. Avisa o C-level quando o escopo de resposta da IA em campanha vai vencer, esgotar ou já falta.'))
on conflict (flag_key) do nothing;

-- Aviso já enviado: uma linha por escopo (ou chave de rota) e motivo.
create table private.eva_reply_scope_alerted (
  scope_key text not null,
  reason text not null check (reason in ('vence_em_breve', 'tentativas', 'sem_escopo')),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  alerted_at timestamptz not null default now(),
  primary key (scope_key, reason)
);
create index eva_reply_scope_alerted_empresa_idx on private.eva_reply_scope_alerted (empresa_id, alerted_at desc);
alter table private.eva_reply_scope_alerted enable row level security;
revoke all on private.eva_reply_scope_alerted from public, anon, authenticated, service_role;
create policy eva_reply_scope_alerted_deny on private.eva_reply_scope_alerted
  for all to authenticated, anon using (false) with check (false);

-- SECURITY DEFINER (justificativa): lê escopos, campanhas e jobs de todas as empresas e grava o controle
-- e a fila private de avisos, que o agendador (service_role) não grava direto. Exige service_role por
-- dentro; search_path vazio; EXECUTE só service_role. Sem chamada externa.
create function public.eva_reply_scope_expiry_tick(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '30s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
  v_today text := to_char((now() at time zone 'America/Sao_Paulo')::date, 'YYYY-MM-DD');
  r record;
  v_horas numeric;
  v_pct numeric;
  v_keys text[];
  v_new integer;
  v_empresas integer := 0;
  v_expiring integer := 0;
  v_attempts integer := 0;
  v_noscope integer := 0;
  v_queued integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_reply_scope_expiry_service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = 'eva.alerta_escopo_resposta' and d.enabled)
     and not exists (select 1 from private.eva_feature_flag_overrides o where o.flag_key = 'eva.alerta_escopo_resposta' and o.enabled) then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  for r in
    select e.id
      from public.crm_empresas e
     where private.eva_patient_plan_flag(e.id, 'eva.alerta_escopo_resposta')
       and exists (select 1 from public.blast_campaigns c where c.empresa_id = e.id and c.status = 'running')
     order by e.id
     limit v_limit
  loop
    v_empresas := v_empresas + 1;
    v_horas := coalesce(nullif(coalesce(
      (select o.config->>'horas_antes' from private.eva_feature_flag_overrides o
        where o.empresa_id = r.id and o.flag_key = 'eva.alerta_escopo_resposta'),
      (select d.config->>'horas_antes' from private.eva_feature_flag_defaults d
        where d.flag_key = 'eva.alerta_escopo_resposta')), '')::numeric, 24);
    if v_horas <= 0 then v_horas := 24; end if;
    v_pct := coalesce(nullif(coalesce(
      (select o.config->>'pct_tentativas' from private.eva_feature_flag_overrides o
        where o.empresa_id = r.id and o.flag_key = 'eva.alerta_escopo_resposta'),
      (select d.config->>'pct_tentativas' from private.eva_feature_flag_defaults d
        where d.flag_key = 'eva.alerta_escopo_resposta')), '')::numeric, 80);
    if v_pct <= 0 or v_pct > 100 then v_pct := 80; end if;

    -- 1. Escopo vence em breve.
    select coalesce(array_agg(s.id::text), '{}') into v_keys
      from private.eva_whatsapp_agent_reply_scopes s
     where s.empresa_id = r.id and s.active
       and s.starts_at <= now()
       and s.expires_at > now()
       and s.expires_at <= now() + make_interval(secs => (v_horas * 3600)::integer)
       and (s.route_kind = 'spontaneous_inbound'
            or exists (select 1 from public.blast_campaigns c
                        where c.id = s.campaign_id and c.empresa_id = r.id and c.status = 'running'))
       and not exists (select 1 from private.eva_reply_scope_alerted a
                        where a.scope_key = s.id::text and a.reason = 'vence_em_breve');
    if coalesce(array_length(v_keys, 1), 0) > 0 then
      v_new := private.eva_vendas_mvp_alert_enqueue(r.id,
        'EVA · alerta crítico' || chr(10) || array_length(v_keys, 1)
        || ' escopo(s) de resposta da IA vencem em menos de ' || trim(to_char(v_horas, 'FM999990.##'))
        || ' h. Quando vencer, a IA deixa de responder os leads da campanha.' || chr(10) || 'Painel: /sistema/saude');
      -- Só marca se o aviso entrou na fila (alerta desligado ou sem destinatário tenta de novo).
      if v_new > 0 then
        insert into private.eva_reply_scope_alerted (scope_key, reason, empresa_id)
        select k, 'vence_em_breve', r.id from unnest(v_keys) k on conflict do nothing;
        v_expiring := v_expiring + array_length(v_keys, 1);
        v_queued := v_queued + v_new;
      end if;
    end if;

    -- 2. Tentativas acima do percentual (inclui esgotado).
    select coalesce(array_agg(s.id::text), '{}') into v_keys
      from private.eva_whatsapp_agent_reply_scopes s
     where s.empresa_id = r.id and s.active
       and s.starts_at <= now()
       and s.expires_at > now()
       and s.used_attempts * 100 >= v_pct * s.max_attempts
       and (s.route_kind = 'spontaneous_inbound'
            or exists (select 1 from public.blast_campaigns c
                        where c.id = s.campaign_id and c.empresa_id = r.id and c.status = 'running'))
       and not exists (select 1 from private.eva_reply_scope_alerted a
                        where a.scope_key = s.id::text and a.reason = 'tentativas');
    if coalesce(array_length(v_keys, 1), 0) > 0 then
      v_new := private.eva_vendas_mvp_alert_enqueue(r.id,
        'EVA · alerta crítico' || chr(10) || array_length(v_keys, 1)
        || ' escopo(s) de resposta da IA passaram de ' || trim(to_char(v_pct, 'FM999990.##'))
        || '% das tentativas. Ao esgotar, a IA deixa de responder.' || chr(10) || 'Painel: /sistema/saude');
      if v_new > 0 then
        insert into private.eva_reply_scope_alerted (scope_key, reason, empresa_id)
        select k, 'tentativas', r.id from unnest(v_keys) k on conflict do nothing;
        v_attempts := v_attempts + array_length(v_keys, 1);
        v_queued := v_queued + v_new;
      end if;
    end if;

    -- 3. Mensagem de cliente sem escopo válido (derivado dos jobs de resposta; uma vez por rota e dia).
    select coalesce(array_agg(distinct (j.device_id::text || ':' || j.agent_id::text || ':' || j.route_kind
             || ':' || coalesce(j.campaign_id::text, '-') || ':' || v_today)), '{}') into v_keys
      from public.agent_message_jobs j
      join public.agents ag on ag.id = j.agent_id and ag.empresa_id = r.id
     where j.route_kind is not null
       and j.device_id is not null
       and j.status in ('pending', 'failed')
       and j.created_at > now() - interval '24 hours'
       -- Só resposta de campanha ativa exige escopo: conversa espontânea num chip sem escopo não é falha.
       and j.route_kind = 'campaign_reply'
       and exists (select 1 from public.blast_campaigns c
                    where c.id = j.campaign_id and c.empresa_id = r.id and c.status = 'running')
       and not exists (
         select 1 from private.eva_whatsapp_agent_reply_scopes s
          where s.empresa_id = r.id and s.device_id = j.device_id and s.agent_id = j.agent_id
            and s.route_kind = j.route_kind
            and s.campaign_id is not distinct from j.campaign_id
            and s.active and s.starts_at <= now() and s.expires_at > now()
            and s.used_attempts < s.max_attempts)
       and not exists (select 1 from private.eva_reply_scope_alerted a
                        where a.scope_key = (j.device_id::text || ':' || j.agent_id::text || ':' || j.route_kind
                              || ':' || coalesce(j.campaign_id::text, '-') || ':' || v_today)
                          and a.reason = 'sem_escopo');
    if coalesce(array_length(v_keys, 1), 0) > 0 then
      v_new := private.eva_vendas_mvp_alert_enqueue(r.id,
        'EVA · alerta crítico' || chr(10) || 'Cliente respondeu e a IA não pôde responder: sem escopo de resposta válido em '
        || array_length(v_keys, 1) || ' rota(s). Renove o escopo para a IA voltar a atender.'
        || chr(10) || 'Painel: /sistema/saude');
      if v_new > 0 then
        insert into private.eva_reply_scope_alerted (scope_key, reason, empresa_id)
        select k, 'sem_escopo', r.id from unnest(v_keys) k on conflict do nothing;
        v_noscope := v_noscope + array_length(v_keys, 1);
        v_queued := v_queued + v_new;
      end if;
    end if;
  end loop;

  return jsonb_build_object('ran', true, 'empresas', v_empresas, 'venceEmBreve', v_expiring,
    'tentativas', v_attempts, 'semEscopo', v_noscope, 'alertsQueued', v_queued);
end;
$$;
revoke all on function public.eva_reply_scope_expiry_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_reply_scope_expiry_tick(integer) to service_role;

notify pgrst, 'reload schema';
commit;
