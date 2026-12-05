-- Trem 5 · Torre de controle (C-Level → Sistema EVA → Saúde dos sistemas).
--
-- Uma leitura só, honesta, do estado de cada elo do negócio (funciona · sem dado · quebrado).
-- Só contagens, datas e flags: nenhum telefone, texto de mensagem, token ou dado de cliente sai daqui.
--
-- Mesmo guarda de public.eva_c_level_system_health: só o dono ativo da Diretoria
-- (private.eva_is_c_level_owner), nunca service_role, EXECUTE só para authenticated.
-- Cada bloco lê numa subtransação própria: tabela ausente ou coluna diferente vira
-- {"erro":"sem_leitura"} e o deploy nunca quebra. Aditiva e somente leitura.

-- SECURITY DEFINER (justificativa): a Torre lê tabelas do schema private (flags, filas, régua)
-- que o papel authenticated não enxerga; a guarda eva_is_c_level_owner restringe ao dono C-Level.
-- dono: Diretoria (dono C-Level ativo) liga e desliga pela central de Ajustes; só leitura, sem flag própria.
create or replace function public.eva_torre_controle_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user uuid := auth.uid();
  v_now timestamptz := now();
  v_sem jsonb := jsonb_build_object('erro', 'sem_leitura');
  v_wpp jsonb;
  v_avisos jsonb;
  v_asaas jsonb;
  v_regua jsonb;
  v_fech jsonb;
  v_chips jsonb;
  v_fluxos jsonb;
  v_sup jsonb;
  v_camp jsonb;
  v_flags jsonb;
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'eva_torre_controle_c_level_owner_required' using errcode = '42501';
  end if;

  -- WhatsApp transacional: sem linha vale o padrão da tabela (modo teste ligado).
  begin
    select jsonb_build_object(
      'linhas', count(*),
      'test_mode', case when count(*) = 0 then true else coalesce(bool_or(s.test_mode), true) end,
      'sem_linha_usa_padrao', count(*) = 0
    ) into v_wpp
    from private.eva_whatsapp_transactional_settings s;
  exception when others then v_wpp := v_sem; end;

  -- Avisos internos pendentes.
  begin
    select jsonb_build_object(
      'pendentes', count(*),
      'mais_antigo_segundos', extract(epoch from v_now - min(a.created_at))::bigint
    ) into v_avisos
    from private.eva_sistema_alertas_whatsapp a
    where a.status = 'pendente';
  exception when others then v_avisos := v_sem; end;

  -- Inbox de eventos do Asaas.
  begin
    select jsonb_build_object(
      'pendentes', count(*) filter (where i.processed_at is null),
      'mais_antigo_segundos',
        extract(epoch from v_now - min(i.received_at) filter (where i.processed_at is null))::bigint
    ) into v_asaas
    from private.eva_finance_asaas_event_inbox i;
  exception when others then v_asaas := v_sem; end;

  -- Régua de cobrança: últimas 3 linhas, só status, passo e vencimento.
  begin
    select jsonb_build_object(
      'total', (select count(*) from private.eva_billing_dunning_messages),
      'ultimas', coalesce(jsonb_agg(jsonb_build_object(
        'status', t.status, 'passo', t.step, 'vencimento', t.scheduled_for
      ) order by t.created_at desc), '[]'::jsonb)
    ) into v_regua
    from (
      select m.status, m.step, m.scheduled_for, m.created_at
      from private.eva_billing_dunning_messages m
      order by m.created_at desc
      limit 3
    ) t;
  exception when others then v_regua := v_sem; end;

  -- Fechamento: 0 = nunca fechado.
  begin
    select jsonb_build_object(
      'controles_periodo', (select count(*) from public.eva_finance_period_controls),
      'fechamentos_mes', (select count(*) from private.eva_finance_month_closes)
    ) into v_fech;
  exception when others then v_fech := v_sem; end;

  -- Chips.
  begin
    select jsonb_build_object(
      'conectados', count(*) filter (where d.status::text = 'connected'),
      'desconectados', count(*) filter (where d.status::text <> 'connected'),
      'membros_pool', (select count(*) from private.eva_chip_pool_members)
    ) into v_chips
    from public.devices d;
  exception when others then v_chips := v_sem; end;

  -- Fluxos.
  begin
    select jsonb_build_object(
      'publicados', (select count(*) from public.eva_flows f where f.status = 'PUBLICADO'),
      'total_fluxos', (select count(*) from public.eva_flows),
      'execucoes', (select count(*) from public.eva_flow_runs)
    ) into v_fluxos;
  exception when others then v_fluxos := v_sem; end;

  -- Supervisor: última rodada.
  begin
    select jsonb_build_object(
      'rodou_em', r.run_at,
      'checks_run', r.checks_run,
      'erros', jsonb_array_length(r.errors)
    ) into v_sup
    from private.eva_supervisor_runs r
    order by r.run_at desc
    limit 1;
    if v_sup is null then v_sup := jsonb_build_object('rodou_em', null, 'checks_run', 0, 'erros', 0); end if;
  exception when others then v_sup := v_sem; end;

  -- Campanhas por aprovação + política global de disparo.
  begin
    select jsonb_build_object(
      'requested', count(*) filter (where c.approval_status = 'requested'),
      'approved', count(*) filter (where c.approval_status = 'approved'),
      'draft', count(*) filter (where c.approval_status = 'draft'),
      'politica_global_ligada',
        coalesce((select p.enabled from private.eva_whatsapp_global_dispatch_policy p limit 1), false)
    ) into v_camp
    from public.blast_campaigns c;
  exception when others then v_camp := v_sem; end;

  -- Flags de disparo: padrão + overrides por empresa (a Diretoria é única, vê todas).
  begin
    select coalesce(jsonb_object_agg(f.flag_key, jsonb_build_object(
      'padrao', f.enabled,
      'empresas_ligadas',
        (select count(*) from private.eva_feature_flag_overrides o where o.flag_key = f.flag_key and o.enabled),
      'empresas_desligadas',
        (select count(*) from private.eva_feature_flag_overrides o where o.flag_key = f.flag_key and not o.enabled)
    )), '{}'::jsonb) into v_flags
    from private.eva_feature_flag_defaults f
    where f.flag_key in ('eva.disparo_seguro', 'eva.queue_kernel');
  exception when others then v_flags := v_sem; end;

  return jsonb_build_object(
    'generated_at', v_now,
    'whatsapp_transacional', v_wpp,
    'avisos', v_avisos,
    'asaas_inbox', v_asaas,
    'cobranca_regua', v_regua,
    'fechamento', v_fech,
    'chips', v_chips,
    'fluxos', v_fluxos,
    'supervisor', v_sup,
    'campanhas', v_camp,
    'disparos_flags', v_flags
  );
end;
$$;

revoke all on function public.eva_torre_controle_status() from public, anon, service_role;
grant execute on function public.eva_torre_controle_status() to authenticated;

comment on function public.eva_torre_controle_status() is
  'Torre de controle: estado de cada elo do negócio em uma leitura só. Somente leitura, só dono C-Level.';
