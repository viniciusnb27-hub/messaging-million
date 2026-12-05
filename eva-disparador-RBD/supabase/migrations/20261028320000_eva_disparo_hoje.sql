-- Escala S6 (28/10): painel "Hoje" do disparo, dentro da tela de Campanhas.
--
-- public.eva_disparo_hoje(empresa, limite de SAIR %, limite de bloqueio %) devolve, em uma
-- chamada, o dia de hoje (America/Sao_Paulo) a partir das fontes que já existem, sem tabela
-- nova e sem copiar número:
--   envios, respostas e quem pediu para sair .. blast_contacts + crm_contact_suppressions
--   meta do dia ............................... soma da cota de disparo de cada chip ativo
--                                                (private.eva_chip_pool_capacity)
--   conversas que a Eva toca .................. conversations + messages dos agentes da empresa
--   respostas enviadas pela Eva ............... message_delivery_outbox dos chips da empresa
--   propostas e vendas ........................ private.eva_sales_proposals + eva_finance_payments
--   custo de IA do dia ........................ eva_ai_cost_daily (teto e alerta da N8)
--   chips ativos, pausados, bloqueados ........ devices + etapa do grupo de chips
-- E já calcula os alertas (SAIR alto, bloqueio alto, custo de IA), para a tela só mostrar.
--
-- SECURITY DEFINER (justificativa): lê private.eva_sales_proposals, private.eva_chip_pool_*
-- e as mensagens dos agentes, que o navegador não alcança. Autoriza por dentro: usuário
-- logado, membro com integrations.read ou executive.read na empresa; service_role não entra.
-- Só leitura; devolve contagens, nenhum dado pessoal. Nenhum efeito externo, nenhuma flag.
begin;

create or replace function public.eva_disparo_hoje(
  p_empresa_id uuid,
  p_sair_limite_pct numeric default 3,
  p_bloqueio_limite_pct numeric default 10
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_now timestamptz := now();
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_start timestamptz := ((now() at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (((now() at time zone 'America/Sao_Paulo')::date + 1))::timestamp at time zone 'America/Sao_Paulo';
  v_sent bigint; v_replied_contacts bigint;
  v_replies bigint; v_active_conv bigint; v_transferred bigint; v_eva_msgs bigint;
  v_optouts bigint;
  v_prop_sent bigint; v_prop_accepted bigint; v_prop_confirmed bigint;
  v_pay_count bigint; v_pay_cents bigint;
  v_cost jsonb;
  v_chips jsonb;
  v_goal bigint;
  v_block_base bigint; v_bad bigint;
  v_sair_pct numeric; v_block_pct numeric;
  v_alerts jsonb := '[]'::jsonb;
begin
  if v_user is null or p_empresa_id is null or coalesce(auth.role(), '') = 'service_role'
     or p_sair_limite_pct is null or p_sair_limite_pct <= 0 or p_sair_limite_pct > 100
     or p_bloqueio_limite_pct is null or p_bloqueio_limite_pct <= 0 or p_bloqueio_limite_pct > 100
     or not (coalesce(private.eva_has_capability(p_empresa_id, 'integrations.read', v_user), false)
          or coalesce(private.eva_has_capability(p_empresa_id, v_user, 'executive.read'), false)) then
    raise exception 'eva_disparo_hoje_forbidden' using errcode = '42501';
  end if;

  -- Envios de campanha de hoje e quem já respondeu entre eles.
  select count(*) filter (where c.status in ('sent', 'replied')),
         count(*) filter (where c.status = 'replied')
    into v_sent, v_replied_contacts
    from public.blast_contacts c
    join public.blast_campaigns k on k.id = c.campaign_id
   where k.empresa_id = p_empresa_id
     and (k.status <> 'completed' or k.completed_at >= v_start)
     and c.sent_at >= v_start and c.sent_at < v_end;

  -- Conversas dos agentes da empresa: quem escreveu hoje, quantas a Eva toca agora.
  select count(*) filter (where c.last_message_at >= v_start and exists (
           select 1 from public.messages m
            where m.conversation_id = c.id and m.role = 'user'
              and m.created_at >= v_start and m.created_at < v_end)),
         count(*) filter (where c.status = 'active' and not c.agent_paused
           and c.last_message_at >= v_now - interval '24 hours'),
         count(*) filter (where c.status = 'transferred' and c.last_message_at >= v_start)
    into v_replies, v_active_conv, v_transferred
    from public.conversations c
    join public.agents a on a.id = c.agent_id
   where a.empresa_id = p_empresa_id
     and c.last_message_at >= v_now - interval '24 hours';

  -- Mensagens que a Eva mandou hoje pelos chips da empresa (sem o código de acesso).
  select count(*) into v_eva_msgs
    from public.message_delivery_outbox o
   where o.device_id in (
           select s.device_id from public.device_empresa_assignments s
            where s.empresa_id = p_empresa_id and s.released_at is null)
     and o.created_at >= v_start and o.created_at < v_end
     and private.eva_chip_pool_outbox_kind(o.source) = 'reply'
     and o.status in ('sending', 'accepted', 'delivered', 'read', 'sent', 'delivery_unknown');

  select count(*) into v_optouts
    from public.crm_contact_suppressions s
   where s.empresa_id = p_empresa_id and s.active
     and s.channel in ('all', 'whatsapp')
     and s.created_at >= v_start and s.created_at < v_end;

  select count(*) filter (where p.sent_at >= v_start and p.sent_at < v_end),
         count(*) filter (where p.accepted_at >= v_start and p.accepted_at < v_end),
         count(*) filter (where p.confirmed_at >= v_start and p.confirmed_at < v_end)
    into v_prop_sent, v_prop_accepted, v_prop_confirmed
    from private.eva_sales_proposals p
   where p.empresa_id = p_empresa_id;

  select count(*), coalesce(sum(p.amount_cents), 0)
    into v_pay_count, v_pay_cents
    from public.eva_finance_payments p
   where p.empresa_id = p_empresa_id and p.status = 'confirmed'
     and p.paid_at >= v_start and p.paid_at < v_end;

  v_cost := coalesce(public.eva_ai_cost_daily(p_empresa_id, v_day, v_day) -> 'rows' -> 0, '{}'::jsonb);

  -- Chips: bloqueado (erro) > pausado (circuito aberto ou quarentena) > ativo; o resto está
  -- fora do ar. Aquecendo e aposentado não entram na taxa nem na meta.
  with assigned as (
    select d.id, d.status::text as status, d.circuit_open_until,
           coalesce(m.stage, 'ativo') as stage
      from public.device_empresa_assignments a
      join public.devices d on d.id = a.device_id
      left join private.eva_chip_pool_members m on m.device_id = d.id and m.empresa_id = p_empresa_id
     where a.empresa_id = p_empresa_id and a.released_at is null
  ), classified as (
    select x.*,
      case
        when x.stage = 'aposentado' then 'retired'
        when x.stage = 'aquecimento' then 'warming'
        when x.status = 'error' then 'blocked'
        when x.stage = 'quarentena'
          or (x.status = 'connected' and x.circuit_open_until > v_now) then 'paused'
        when x.status = 'connected' then 'active'
        else 'offline' end as klass
      from assigned x
  )
  select jsonb_build_object(
           'active', count(*) filter (where klass = 'active'),
           'paused', count(*) filter (where klass = 'paused'),
           'blocked', count(*) filter (where klass = 'blocked'),
           'offline', count(*) filter (where klass = 'offline'),
           'warming', count(*) filter (where klass = 'warming'),
           'total', count(*) filter (where klass <> 'retired')),
         coalesce(sum(coalesce((private.eva_chip_pool_capacity(id) -> 'caps' ->> 'blast')::integer, 0))
           filter (where klass = 'active'), 0),
         count(*) filter (where klass in ('active', 'paused', 'blocked', 'offline')),
         count(*) filter (where klass in ('paused', 'blocked'))
    into v_chips, v_goal, v_block_base, v_bad
    from classified;

  v_sair_pct := case when v_sent > 0 then round(v_optouts * 100.0 / v_sent, 1) else 0 end;
  v_block_pct := case when v_block_base > 0 then round(v_bad * 100.0 / v_block_base, 1) else 0 end;

  -- Com poucos envios a taxa de SAIR oscila demais para alarmar.
  if v_sent >= 50 and v_sair_pct > p_sair_limite_pct then
    v_alerts := v_alerts || jsonb_build_object('code', 'sair_alto', 'level', 'alert',
      'value', v_sair_pct, 'limit', p_sair_limite_pct);
  end if;
  if v_block_base > 0 and v_block_pct > p_bloqueio_limite_pct then
    v_alerts := v_alerts || jsonb_build_object('code', 'bloqueio_alto', 'level', 'alert',
      'value', v_block_pct, 'limit', p_bloqueio_limite_pct);
  end if;
  if v_cost ->> 'status' in ('atencao', 'estourado') then
    v_alerts := v_alerts || jsonb_build_object('code', 'custo_ia_' || (v_cost ->> 'status'),
      'level', case when v_cost ->> 'status' = 'estourado' then 'alert' else 'warning' end,
      'value', coalesce((v_cost ->> 'cost_cents')::bigint, 0), 'limit', (v_cost ->> 'cap_cents')::bigint);
  end if;

  return jsonb_build_object(
    'generatedAt', v_now,
    'day', v_day,
    'sent', v_sent,
    'goal', v_goal,
    'replies', greatest(v_replies, v_replied_contacts),
    'conversations', jsonb_build_object('active', v_active_conv, 'transferred', v_transferred,
      'evaMessages', v_eva_msgs),
    'proposals', jsonb_build_object('sent', v_prop_sent, 'accepted', v_prop_accepted,
      'confirmed', v_prop_confirmed),
    'payments', jsonb_build_object('count', v_pay_count, 'cents', v_pay_cents),
    'aiCost', jsonb_build_object('cents', coalesce((v_cost ->> 'cost_cents')::bigint, 0),
      'calls', coalesce((v_cost ->> 'calls')::bigint, 0),
      'capCents', (v_cost ->> 'cap_cents')::bigint,
      'status', coalesce(v_cost ->> 'status', 'ok')),
    'chips', v_chips,
    'optOuts', jsonb_build_object('count', v_optouts, 'pct', v_sair_pct, 'limitPct', p_sair_limite_pct),
    'blockRate', jsonb_build_object('pct', v_block_pct, 'limitPct', p_bloqueio_limite_pct),
    'alerts', v_alerts
  );
end;
$$;

revoke all on function public.eva_disparo_hoje(uuid, numeric, numeric) from public, anon;
grant execute on function public.eva_disparo_hoje(uuid, numeric, numeric) to authenticated;

comment on function public.eva_disparo_hoje(uuid, numeric, numeric) is
  'Painel Hoje do disparo (S6): envios x meta, respostas, conversas, propostas, pagamentos, custo de IA, chips e alertas de SAIR e bloqueio. Só leitura, só contagens. SECURITY DEFINER: lê o schema private; exige integrations.read ou executive.read na empresa.';

commit;
