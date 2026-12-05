-- Trem de Públicos (10/11/2026), frente A: a aba "Agentes juntos" passa a mostrar o grupo do
-- agente, os públicos que ele atende e o desempenho dos últimos 7 dias.
--
-- CREATE OR REPLACE aditivo de public.eva_agentes_unificados_overview (20261028410000, única
-- definição até aqui): nada sai do retorno. Cada item de agents[] ganha:
--   * role_group: grupo na tela (venda, suporte, pos_venda);
--   * publicos: [{id, nome}] dos públicos que apontam para o agente (20261118000000);
--   * metrics_7d: {enviadas, respostas, vendas, sair, custo_cents} dos últimos 7 dias:
--       enviadas  = contatos de campanha do agente enviados (blast_contacts sent/replied/sem confirmação);
--       respostas = desses, os que responderam (status replied);
--       vendas    = eventos sale_won do agente (ai_sales_events);
--       sair      = desses envios, os que pediram para sair (crm_contact_suppressions ativa criada
--                   no período, mesmo casamento de private.eva_campaign_optouts_since);
--       custo_cents = IA do agente (ai_llm_usage x câmbio) + chip e taxa de pagamento rateados
--                   por public.eva_sale_cost_report (agrupado por agente, mesmos 7 dias).
-- O topo ganha publicos_flag (eva.agentes_publicos). Mesma checagem de Diretoria de antes.
-- SECURITY DEFINER (justificativa): igual a 20261028410000; lê tabelas de private e confere a
-- Diretoria (private.eva_patient_principal_assert) no corpo; EXECUTE só para authenticated.
-- Só leitura; nenhum efeito externo.
begin;

create or replace function public.eva_agentes_unificados_overview(p_empresa uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_day timestamptz := (now() at time zone 'America/Sao_Paulo')::date::timestamp at time zone 'America/Sao_Paulo';
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_since timestamptz := now() - interval '7 days';
  v_brl numeric := coalesce((select s.usd_brl from public.eva_cost_settings s where s.empresa_id = p_empresa), 5.50);
  v_cost jsonb;
  v_robots jsonb;
  v_agents jsonb;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', r.k,
      'enabled', private.eva_robot_enabled(p_empresa, r.k),
      'sent_today', r.sent, 'conversations_today', r.convs, 'extra_today', r.extra,
      'runtime', private.eva_robot_runtime_get(p_empresa, r.k)) order by r.ord), '[]'::jsonb)
    into v_robots
    from (values
      (1, 'followup',
        (select count(*) from private.eva_followup_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        (select count(distinct t.conversation_id) from private.eva_followup_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        null::bigint),
      (2, 'cobranca',
        (select count(*) from private.eva_billing_dunning_messages m where m.empresa_id = p_empresa and m.status = 'SENT' and m.sent_at >= v_day),
        (select count(distinct m.conversation_id) from private.eva_billing_dunning_messages m where m.empresa_id = p_empresa and m.status = 'SENT' and m.sent_at >= v_day),
        null::bigint),
      (3, 'pos_consulta',
        (select count(*) from private.eva_postconsult_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        (select count(distinct t.conversation_id) from private.eva_postconsult_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        null::bigint),
      (4, 'conciliacao', null::bigint, null::bigint,
        (select count(*) from public.eva_data_quality_issues q where q.empresa_id = p_empresa and q.status = 'OPEN'
            and q.issue_code in (select c.code from private.eva_finance_daily_reconciliation_codes() c))),
      (5, 'humano_b2b',
        (select count(*) from public.ai_sales_events e where e.empresa_id = p_empresa and e.event_type = 'human_transfer' and e.occurred_at >= v_day),
        (select count(distinct e.conversation_id) from public.ai_sales_events e where e.empresa_id = p_empresa and e.event_type = 'human_transfer' and e.occurred_at >= v_day),
        null::bigint)
    ) as r(ord, k, sent, convs, extra);

  -- Chip e taxa rateados por agente, com a mesma conta do relatório de custo por venda.
  select coalesce(jsonb_object_agg(row_item->>'group_id', row_item), '{}'::jsonb) into v_cost
    from jsonb_array_elements(
      public.eva_sale_cost_report(p_empresa, v_today - 6, v_today, 'agent')->'rows') row_item
   where row_item->>'group_id' is not null;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id,
      'conversations_today', (select count(*) from public.conversations c where c.agent_id = a.id and c.last_message_at >= v_day),
      'sales_today', (select count(*) from public.ai_sales_events e where e.agent_id = a.id and e.event_type = 'sale_won' and e.occurred_at >= v_day),
      'ai_cost_cents_today', (select round(coalesce(sum(u.estimated_cost_usd), 0) * v_brl * 100)::bigint
                               from public.ai_llm_usage u where u.agent_id = a.id and u.occurred_at >= v_day),
      'runtime', private.eva_robot_runtime_get(p_empresa, 'agent:' || a.id::text),
      'role_group', a.role_group,
      'publicos', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome) order by p.ordem, p.nome)
                              from public.eva_publicos p
                             where p.empresa_id = p_empresa and p.agent_id = a.id), '[]'::jsonb),
      'metrics_7d', jsonb_build_object(
        'enviadas', coalesce(b.enviadas, 0),
        'respostas', coalesce(b.respostas, 0),
        'vendas', (select count(*) from public.ai_sales_events e
                    where e.empresa_id = p_empresa and e.agent_id = a.id
                      and e.event_type = 'sale_won' and e.occurred_at >= v_since),
        'sair', coalesce(b.sair, 0),
        'custo_cents',
          (select round(coalesce(sum(u.estimated_cost_usd), 0) * v_brl * 100)::bigint
             from public.ai_llm_usage u where u.agent_id = a.id and u.occurred_at >= v_since)
          + coalesce((v_cost->(a.id::text)->>'chip_cost_cents')::bigint, 0)
          + coalesce((v_cost->(a.id::text)->>'fee_cost_cents')::bigint, 0))
    )), '[]'::jsonb)
    into v_agents
    from public.agents a
    left join lateral (
      select count(*) filter (where bc.status in ('sent', 'replied', 'delivery_unknown')) as enviadas,
             count(*) filter (where bc.status = 'replied') as respostas,
             sum(case when exists (
                   select 1 from public.crm_contact_suppressions s
                    where s.empresa_id = p_empresa and s.active and s.channel in ('all', 'whatsapp')
                      and s.created_at >= v_since
                      and ((bc.lead_id is not null and s.lead_id = bc.lead_id)
                        or (s.destination_hash is not null and s.destination_hash =
                            coalesce(bc.destination_hash, private.eva_campaign_launch_hash(bc.phone)))))
                 then 1 else 0 end)::bigint as sair
        from public.blast_contacts bc
        join public.blast_campaigns campaign on campaign.id = bc.campaign_id
       where campaign.agent_id = a.id and campaign.empresa_id = p_empresa
         and bc.sent_at >= v_since
    ) b on true
   where a.empresa_id = p_empresa and a.status <> 'inactive';

  return jsonb_build_object('robots', v_robots, 'agents', v_agents,
    'voice_flag', private.eva_chips_flag(p_empresa, 'eva.agentes_voz_resposta'),
    'publicos_flag', private.eva_chips_flag(p_empresa, 'eva.agentes_publicos'),
    'generated_at', now());
end $$;

revoke all on function public.eva_agentes_unificados_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_agentes_unificados_overview(uuid) to authenticated;

commit;
