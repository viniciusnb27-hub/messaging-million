-- Trem Vendas MVP · G1: sincronia LSX depois da baixa não desiste mais em silêncio.
--
-- Quem pagou e não foi liberado na LSX ficava sem acesso sem ninguém ver em três casos:
--   1. env ausente (EVA_CLINIC_FINANCIAL_SYNC_ENABLED != true): o worker não lia a fila, sem log;
--   2. configuração inválida (gate, autorização, modo de suspensão): só um log de erro;
--   3. erro da LSX: a linha vira UNKNOWN e é retentada com backoff (20261019230300), mas o aviso só
--      chegava como item de qualidade de dado depois da 6ª tentativa, sem WhatsApp para a Diretoria.
-- A retentativa continua sendo a do banco (next_attempt_at, 1-2-4… min, teto 6 h) e o ciclo
-- seguinte do asaas-payment-inbox-worker; nenhum job novo no agendador e nenhuma chamada à LSX
-- aqui (o limite de 25 vidas por rodada do worker fica intacto).
-- Esta migration acrescenta:
--   - a flag eva.lsx_sync_retentativa (OFF);
--   - public.eva_clinic_lsx_sync_pendencias_tick: o worker chama ao fim de cada rodada. Cada linha
--     de sincronia pendente vira uma pendência idempotente em public.eva_data_quality_issues
--     (issue_code lsx_sync_pendente, uma por linha de sincronia = por baixa/versão financeira);
--     passou de N tentativas ou X minutos, sai UM aviso para a Diretoria pela fila
--     private.eva_sistema_alertas_whatsapp (via eva_vendas_mvp_alert_enqueue, que respeita
--     eva.alertas_clevel_whatsapp);
--   - um gatilho que fecha a pendência quando a linha é verificada ou substituída.
-- Aditiva. Não aplicar em produção sem o dono pedir. Rollback: forward-fix.
begin;

-- dono: Ederson liga e desliga pela central de Ajustes (eva.lsx_sync_retentativa; config.tentativas
-- padrão 6, config.minutos padrão 30, config.carencia_minutos padrão 5).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.lsx_sync_retentativa', false,
  jsonb_build_object('tentativas', 6, 'minutos', 30, 'carencia_minutos', 5,
    'note', 'Desligado. Pagamento sem liberação na LSX vira pendência e aviso único à Diretoria.'))
on conflict (flag_key) do nothing;

-- Busca rápida das pendências abertas deste tipo (o tick e o gatilho filtram por elas).
create index if not exists eva_data_quality_issues_lsx_pendente_idx
  on public.eva_data_quality_issues (entity_id)
  where issue_code = 'lsx_sync_pendente' and status in ('OPEN', 'ACKNOWLEDGED');

-- Lê um número da config da flag (override da empresa, senão padrão), dentro de [p_min, p_max].
-- SECURITY INVOKER; só roda dentro do tick abaixo.
create function private.eva_lsx_sync_retentativa_config(p_empresa uuid, p_key text, p_default integer,
  p_min integer, p_max integer)
returns integer
language sql
stable
security invoker
set search_path = ''
as $$
  select least(greatest(coalesce(
    (select case when o.config->>p_key ~ '^[0-9]{1,6}$' then (o.config->>p_key)::integer end
       from private.eva_feature_flag_overrides o
      where o.empresa_id = p_empresa and o.flag_key = 'eva.lsx_sync_retentativa'),
    (select case when d.config->>p_key ~ '^[0-9]{1,6}$' then (d.config->>p_key)::integer end
       from private.eva_feature_flag_defaults d where d.flag_key = 'eva.lsx_sync_retentativa'),
    p_default), p_min), p_max);
$$;
revoke all on function private.eva_lsx_sync_retentativa_config(uuid, text, integer, integer, integer)
  from public, anon, authenticated, service_role;

-- Fecha pendências (RESOLVED) sem quebrar no unique (empresa, entidade, código, status): se já existe
-- uma RESOLVED gêmea, a pendência aberta é apagada em vez de atualizada. Devolve quantas fechou.
-- SECURITY DEFINER (justificativa): atualiza public.eva_data_quality_issues a partir do gatilho e do tick;
-- search_path vazio; sem EXECUTE para nenhum papel da API.
create function private.eva_lsx_sync_pendencia_close(p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_closed integer := 0;
begin
  foreach v_id in array coalesce(p_ids, '{}'::uuid[]) loop
    begin
      update public.eva_data_quality_issues
         set status = 'RESOLVED', resolved_at = now()
       where id = v_id and status in ('OPEN', 'ACKNOWLEDGED');
      if found then v_closed := v_closed + 1; end if;
    exception when unique_violation then
      -- Já existe a gêmea RESOLVED (ou a outra aberta fechou antes): a aberta sai.
      delete from public.eva_data_quality_issues where id = v_id and status in ('OPEN', 'ACKNOWLEDGED');
      v_closed := v_closed + 1;
    end;
  end loop;
  return v_closed;
end;
$$;
revoke all on function private.eva_lsx_sync_pendencia_close(uuid[]) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê private.eva_clinic_financial_reconciliations e grava a fila
-- private de avisos, que o worker (service_role) não lê nem grava direto. Exige service_role por
-- dentro, só toca a empresa/produto recebidos, search_path vazio; EXECUTE só service_role.
-- p_reason é um código curto (sem dado de cliente) do motivo visto pelo worker nesta rodada.
create function public.eva_clinic_lsx_sync_pendencias_tick(
  p_empresa_id uuid, p_product_id uuid, p_reason text, p_limit integer default 200)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 200), 1), 1000);
  v_reason text := case when p_reason ~ '^[a-z0-9_]{2,80}$' then p_reason else 'unknown' end;
  v_tentativas integer;
  v_minutos integer;
  v_carencia integer;
  r record;
  v_issue public.eva_data_quality_issues%rowtype;
  v_pending integer := 0;
  v_opened integer := 0;
  v_resolved integer := 0;
  v_due uuid[] := '{}';
  v_alerts integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_lsx_sync_pendencias_service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_product_id is null then
    raise exception 'eva_lsx_sync_pendencias_scope_required' using errcode = '22023';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.lsx_sync_retentativa') then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;
  v_tentativas := private.eva_lsx_sync_retentativa_config(p_empresa_id, 'tentativas', 6, 1, 50);
  v_minutos := private.eva_lsx_sync_retentativa_config(p_empresa_id, 'minutos', 30, 1, 10080);
  v_carencia := private.eva_lsx_sync_retentativa_config(p_empresa_id, 'carencia_minutos', 5, 0, 1440);

  -- Pendência fechada à mão (ou perdida) cuja linha já saiu da fila: fecha aqui também.
  v_resolved := private.eva_lsx_sync_pendencia_close((
    select coalesce(array_agg(i.id), '{}'::uuid[]) from public.eva_data_quality_issues i
     where i.empresa_id = p_empresa_id
       and i.entity_type = 'clinic.financial_reconciliation'
       and i.issue_code = 'lsx_sync_pendente'
       and i.status in ('OPEN', 'ACKNOWLEDGED')
       and not exists (
         select 1 from private.eva_clinic_financial_reconciliations q
          where q.id = i.entity_id and q.status in ('READY', 'CLAIMED', 'UNKNOWN'))));

  -- Linha pendente: já falhou na LSX (UNKNOWN) ou ninguém a processou depois da carência.
  for r in
    select q.id, q.status, q.attempts, q.created_at, q.next_attempt_at
      from private.eva_clinic_financial_reconciliations q
     where q.empresa_id = p_empresa_id and q.product_id = p_product_id
       and (q.status = 'UNKNOWN'
            or (q.status in ('READY', 'CLAIMED') and q.created_at <= now() - make_interval(mins => v_carencia)))
     order by q.created_at
     limit v_limit
  loop
    v_pending := v_pending + 1;
    select * into v_issue from public.eva_data_quality_issues i
     where i.empresa_id = p_empresa_id and i.entity_type = 'clinic.financial_reconciliation'
       and i.entity_id = r.id and i.issue_code = 'lsx_sync_pendente' and i.status in ('OPEN', 'ACKNOWLEDGED')
     order by i.detected_at limit 1
     for update;
    if not found then
      insert into public.eva_data_quality_issues
        (empresa_id, product_id, entity_type, entity_id, issue_code, severity, evidence)
      values (p_empresa_id, p_product_id, 'clinic.financial_reconciliation', r.id, 'lsx_sync_pendente', 'WARNING',
        jsonb_build_object('reason', v_reason, 'syncStatus', r.status, 'attempts', r.attempts,
          'pendingSince', r.created_at, 'nextAttemptAt', r.next_attempt_at, 'lastSeenAt', now()))
      on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing
      returning * into v_issue;
      if v_issue.id is null then continue; end if;
      v_opened := v_opened + 1;
    else
      update public.eva_data_quality_issues
         set evidence = evidence || jsonb_build_object('reason', v_reason, 'syncStatus', r.status,
               'attempts', r.attempts, 'nextAttemptAt', r.next_attempt_at, 'lastSeenAt', now())
       where id = v_issue.id
       returning * into v_issue;
    end if;
    if v_issue.evidence->>'alertedAt' is null
       and (r.attempts >= v_tentativas or r.created_at <= now() - make_interval(mins => v_minutos)) then
      v_due := v_due || v_issue.id;
    end if;
    v_issue := null;
  end loop;

  -- Um aviso por rodada, com a contagem; cada pendência é avisada uma vez só. Se a fila não
  -- aceitar (eva.alertas_clevel_whatsapp desligada ou sem destinatário), nada é marcado e a próxima
  -- rodada tenta de novo.
  if cardinality(v_due) > 0 then
    v_alerts := private.eva_vendas_mvp_alert_enqueue(p_empresa_id,
      'EVA · alerta crítico' || chr(10) || cardinality(v_due)
      || ' pagamento(s) recebido(s) ainda sem liberação na LSX (há mais de ' || v_minutos
      || ' min ou após ' || v_tentativas || ' tentativas). Motivo: ' || v_reason || '.' || chr(10)
      || 'Painel: /sistema/saude');
    if v_alerts > 0 then
      update public.eva_data_quality_issues
         set severity = 'ERROR', evidence = evidence || jsonb_build_object('alertedAt', now())
       where id = any(v_due);
    end if;
  end if;

  return jsonb_build_object('ran', true, 'reason', v_reason, 'pending', v_pending, 'opened', v_opened,
    'resolved', v_resolved, 'alertDue', cardinality(v_due), 'alertsQueued', v_alerts);
end;
$$;
revoke all on function public.eva_clinic_lsx_sync_pendencias_tick(uuid, uuid, text, integer)
  from public, anon, authenticated;
grant execute on function public.eva_clinic_lsx_sync_pendencias_tick(uuid, uuid, text, integer) to service_role;

-- A pendência fecha assim que a linha é verificada ou substituída, com a flag ligada ou não
-- (só existe pendência criada com a flag ligada).
-- SECURITY DEFINER (justificativa): gatilho em tabela private que atualiza a tabela de qualidade de
-- dado; sem EXECUTE para nenhum papel da API.
create function private.eva_clinic_lsx_sync_pendencia_resolve()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Nunca propaga erro para o UPDATE da sincronia: falhou aqui, o tick fecha a pendência na próxima rodada.
  begin
    perform private.eva_lsx_sync_pendencia_close((
      select coalesce(array_agg(i.id), '{}'::uuid[]) from public.eva_data_quality_issues i
       where i.entity_type = 'clinic.financial_reconciliation' and i.entity_id = new.id
         and i.issue_code = 'lsx_sync_pendente' and i.status in ('OPEN', 'ACKNOWLEDGED')));
  exception when others then
    raise warning 'eva_lsx_sync_pendencia_resolve falhou (sqlstate %): o tick fecha na próxima rodada', sqlstate;
  end;
  return new;
end;
$$;
revoke all on function private.eva_clinic_lsx_sync_pendencia_resolve() from public, anon, authenticated, service_role;
create trigger trg_eva_clinic_lsx_sync_pendencia_resolve
  after update of status on private.eva_clinic_financial_reconciliations
  for each row when (new.status in ('VERIFIED', 'SUPERSEDED') and old.status is distinct from new.status)
  execute function private.eva_clinic_lsx_sync_pendencia_resolve();

commit;
