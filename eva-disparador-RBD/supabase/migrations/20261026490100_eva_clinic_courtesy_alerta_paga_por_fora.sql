-- Cortesia: nenhuma cortesia em vigor corta o acesso sozinha no vencimento sem alerta, e a
-- Diretoria pode marcar "paga por fora (sem cobrança pela Eva)" (revisão de 25/10, item 6).
--
-- Antes: no dia do vencimento o estado financeiro virava CANCELADO e a reconciliação inativava
-- o paciente na LSX, inclusive quem paga a clínica por fora. Ninguém era avisado.
--
-- Regras do dono (25/10):
-- * A Diretoria recebe um alerta 7 dias antes de cada vencimento
--   (private.eva_clinic_courtesy_expiry_alerts + item em eva_data_quality_issues + item no painel
--   de saúde, que já avisa o dono). O alerta é criado pelo worker que já roda a cada 60 s
--   (eva_clinic_courtesy_lsx_claim, chamado pelo asaas-payment-inbox-worker).
-- * Sem alerta não há corte: o fim efetivo da cortesia é
--   greatest(fim, alerta + min(7 dias, duração da cortesia)). Sem alerta registrado quando já
--   deveria haver, a cortesia segue em vigor (cobertura móvel na LSX) até o alerta sair.
-- * "Paga por fora (sem cobrança pela Eva)": a cortesia ATIVA fica sem fim, com acesso mantido na
--   LSX (plano 203, validade móvel: 1º dia do mês seguinte ao próximo) e no pronto atendimento.
--   Status continua CORTESIA (nunca gera cobrança individual nem comissão), com
--   detail.courtesy_paid_externally=true. Liga e desliga só pela Diretoria, um paciente por vez,
--   com motivo, comando, ledger da cortesia e evento.
-- * Cortesia que termina sem pagamento continua virando OPORTUNIDADE, nunca CANCELADO.
--   Os 32 importados seguem em CORTESIA; nada aqui encerra, revoga ou converte cortesia.
--
-- Versão do estado: a cortesia comum com o fim de sempre gera a mesma versão de antes (nenhuma
-- ressincronização em massa na LSX). Muda só quando o fim efetivo muda ou na paga por fora.
-- Sem provedor, segredo ou cobrança.
begin;

-- 1. Paga por fora: três colunas na cortesia (o gatilho de imutabilidade não as trava; a RPC só
--    aceita cortesia ATIVA).
alter table private.eva_clinic_courtesies
  add column paid_externally_at timestamptz,
  add column paid_externally_by_user_id uuid references auth.users(id),
  add column paid_externally_reason text
    check (paid_externally_reason is null or length(btrim(paid_externally_reason)) between 3 and 500);
alter table private.eva_clinic_courtesies add constraint eva_clinic_courtesies_paid_externally_check
  check ((paid_externally_at is null)=(paid_externally_reason is null));
create index eva_clinic_courtesies_paid_externally_by_idx on private.eva_clinic_courtesies(paid_externally_by_user_id)
  where paid_externally_by_user_id is not null;

do $$
declare c text;
begin
  for c in select conname from pg_catalog.pg_constraint where conrelid='private.eva_clinic_courtesy_ledger'::regclass
    and contype='c' and pg_catalog.pg_get_constraintdef(oid) like '%MARK_TEST%' loop
    execute format('alter table private.eva_clinic_courtesy_ledger drop constraint %I',c);
  end loop;
end $$;
alter table private.eva_clinic_courtesy_ledger add constraint eva_clinic_courtesy_ledger_action_check
  check (action in ('GRANT','EXTEND','CLOSE','CONVERT','MARK_TEST','UNMARK_TEST','PAID_EXTERNALLY','PAID_EXTERNALLY_OFF'));

-- 2. Alertas de vencimento: um por cortesia e data de fim (estender cria outro).
create table private.eva_clinic_courtesy_expiry_alerts (
  id uuid primary key default gen_random_uuid(),
  courtesy_id uuid not null references private.eva_clinic_courtesies(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  ends_at timestamptz not null,
  alerted_at timestamptz not null default now(),
  unique (courtesy_id,ends_at)
);
create index eva_clinic_courtesy_expiry_alerts_scope_idx on private.eva_clinic_courtesy_expiry_alerts(empresa_id,product_id,alerted_at);
create index eva_clinic_courtesy_expiry_alerts_client_idx on private.eva_clinic_courtesy_expiry_alerts(client_id);
alter table private.eva_clinic_courtesy_expiry_alerts enable row level security;
create policy eva_clinic_courtesy_expiry_alerts_no_direct_access on private.eva_clinic_courtesy_expiry_alerts
  for all using (false) with check (false);
revoke all on private.eva_clinic_courtesy_expiry_alerts from public,anon,authenticated,service_role;

-- Fim efetivo da cortesia. null = sem fim (paga por fora, ou chegou o fim sem alerta emitido).
--   * com alerta: greatest(fim, alerta + min(7 dias, duração) - 1 h). O alerta no prazo (até 1 h
--     de atraso) mantém o fim de sempre; alerta atrasado empurra o fim, para a Diretoria ter os
--     7 dias;
--   * sem alerta e antes do fim: o fim de sempre (o worker ainda alerta a tempo);
--   * sem alerta e fim passado: sem fim, até o alerta sair.
-- Sem EXECUTE para os papéis da API: só as funções DEFINER da cortesia a chamam.
create function private.eva_clinic_courtesy_effective_end(k private.eva_clinic_courtesies)
returns timestamptz language sql stable set search_path='' as $$
  select case
    when k.id is null then null
    when k.status<>'ATIVA' then k.ends_at
    when k.paid_externally_at is not null then null
    when a.alerted_at is not null
      then greatest(k.ends_at,a.alerted_at+least(interval '7 days',k.ends_at-k.starts_at)-interval '1 hour')
    when pg_catalog.now()<k.ends_at then k.ends_at
    else null end
  from (select 1) one
  left join private.eva_clinic_courtesy_expiry_alerts a on a.courtesy_id=k.id and a.ends_at=k.ends_at;
$$;
revoke all on function private.eva_clinic_courtesy_effective_end(private.eva_clinic_courtesies) from public,anon,authenticated,service_role;

-- Validade móvel enviada à LSX quando a cortesia não tem fim: meia-noite (São Paulo) do 1º dia do
-- mês seguinte ao próximo. Muda uma vez por mês, então a LSX recebe uma renovação por mês.
create function private.eva_clinic_courtesy_rolling_coverage()
returns timestamptz language sql stable set search_path='' as $$
  select ((pg_catalog.date_trunc('month',(pg_catalog.now() at time zone 'America/Sao_Paulo'))+interval '2 months')::timestamp)
    at time zone 'America/Sao_Paulo';
$$;
revoke all on function private.eva_clinic_courtesy_rolling_coverage() from public,anon,authenticated,service_role;

-- 3. Camada da cortesia no estado financeiro (corpo de 20261026200100) com o fim efetivo e a paga
--    por fora. Mesma assinatura, dono, ACL e SECURITY DEFINER (create or replace).
create or replace function private.eva_patient_plan_financial_state_before_upgrade(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_courtesy(p_empresa_id,p_product_id,p_client_id);
  k private.eva_clinic_courtesies; v_status text; v_last date; v_contract_at timestamptz; v_end timestamptz;
  v_cover timestamptz; v_external boolean;
begin
  -- An own paid or overdue plan, a post-paid life or the staff courtesy governs.
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  k:=private.eva_clinic_courtesy_current(p_empresa_id,p_product_id,p_client_id);
  if k.id is null then return state; end if;
  v_external:=k.status='ATIVA' and k.paid_externally_at is not null;
  -- 20261026490100: never cut by date without the Diretoria alert (effective end), never while paid externally.
  v_end:=private.eva_clinic_courtesy_effective_end(k);
  -- The flag does not end a courtesy: only its date or the owner does.
  v_status:=case when k.status='ATIVA' and v_end is not null and v_end<=now() then 'ENCERRADA' else k.status end;
  -- A live own contract (a draft waiting for its first payment) governs when it
  -- predates the courtesy, or once the courtesy has ended.
  if state->>'contractId' is not null and state->>'financialStatus' is distinct from 'CANCELADO' then
    if v_status<>'ATIVA' then return state; end if;
    select c.created_at into v_contract_at from public.eva_finance_contracts c
      where c.id=(state->>'contractId')::uuid and c.empresa_id=p_empresa_id;
    if v_contract_at is null or v_contract_at<=k.starts_at then return state; end if;
  end if;
  if v_status='ATIVA' and k.starts_at<=now() then
    -- Without the LSX Individual binding in the catalog the courtesy cannot open the PA.
    if not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then return state; end if;
    v_cover:=coalesce(v_end,greatest(k.ends_at,private.eva_clinic_courtesy_rolling_coverage()));
    v_last:=private.eva_clinic_courtesy_last_day(v_cover);
    return jsonb_build_object('role','holder','contractId',null,'financialStatus','PAGANTE','canConsultPaid',true,
      'coverageUntil',v_cover,'planCode','CORTESIA_30_DIAS',
      'planLabel',case when v_external then 'Paga por fora (sem cobrança pela Eva)' else 'Cortesia até '||to_char(v_last,'DD/MM') end,
      'providerPlanId',to_jsonb(203),'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus','ATIVA',
      'courtesyUntil',case when v_external then null else v_cover end,
      'courtesyLastDay',case when v_external then null else v_last end,
      'courtesyPaidExternally',v_external,'courtesyExpiryAlertPending',not v_external and v_end is null,
      'version',encode(extensions.digest((jsonb_build_object('clinicCourtesyId',k.id,'status','PAGANTE',
        'coverageUntil',v_cover,'clientId',p_client_id)
        ||case when v_external then jsonb_build_object('paidExternally',true) else '{}'::jsonb end)::text,'sha256'),'hex'));
  end if;
  v_last:=private.eva_clinic_courtesy_last_day(coalesce(v_end,k.ends_at));
  -- Ended: CANCELADO so the reconciliation inactivates LSX, which was ACTIVE
  -- during the courtesy. The version mixes in the inner one, so an older
  -- CANCELADO already verified does not hide this change.
  return jsonb_build_object('role',coalesce(state->>'role','holder'),
    'contractId',case when state->>'financialStatus'='CANCELADO' then state->'contractId' else 'null'::jsonb end,
    'financialStatus','CANCELADO','canConsultPaid',false,'coverageUntil',null,'planCode',state->'planCode','providerPlanId',null,
    'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus',v_status,'courtesyUntil',coalesce(v_end,k.ends_at),
    'courtesyLastDay',v_last,
    'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','CANCELADO','courtesyStatus',v_status,
      'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state_before_upgrade(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- 4. A cortesia como a Diretoria vê: fim efetivo, alerta e paga por fora (mesma assinatura).
create or replace function private.eva_clinic_courtesy_view(k private.eva_clinic_courtesies)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('courtesyId',k.id,'clientId',k.client_id,'status',k.status,
    'effectiveStatus',case when k.status='ATIVA' and e.v is not null and e.v<=now() then 'ENCERRADA' else k.status end,
    'expired',k.status='ATIVA' and e.v is not null and e.v<=now(),
    'startsAt',k.starts_at,'endsAt',k.ends_at,'lastDay',private.eva_clinic_courtesy_last_day(k.ends_at),
    'effectiveEndsAt',e.v,'effectiveLastDay',case when e.v is not null then private.eva_clinic_courtesy_last_day(e.v) end,
    'paidExternally',k.status='ATIVA' and k.paid_externally_at is not null,'paidExternallyAt',k.paid_externally_at,
    'expiryAlertAt',(select a.alerted_at from private.eva_clinic_courtesy_expiry_alerts a where a.courtesy_id=k.id and a.ends_at=k.ends_at),
    'reason',k.reason,'grantedVia',k.granted_via,'testAccount',k.test_account,
    'closedAt',k.closed_at,'closeReason',k.close_reason)
  from (select private.eva_clinic_courtesy_effective_end(k) v) e;
$$;
revoke all on function private.eva_clinic_courtesy_view(private.eva_clinic_courtesies) from public,anon,authenticated,service_role;

-- 5. Varredura do worker: alerta a Diretoria 7 dias antes de cada vencimento e mantém o direito
--    do pronto atendimento com o mesmo fim efetivo que a LSX recebe. Sem EXECUTE para os papéis
--    da API: roda dentro de eva_clinic_courtesy_lsx_claim (DEFINER, service_role).
create function private.eva_clinic_courtesy_expiry_sweep(p_empresa uuid,p_product uuid)
returns jsonb language plpgsql set search_path='' as $$
declare k private.eva_clinic_courtesies; st jsonb; v_alerts integer:=0; v_synced integer:=0; n integer;
begin
  for k in select c.* from private.eva_clinic_courtesies c
    where c.empresa_id=p_empresa and c.product_id=p_product and c.status='ATIVA' and c.paid_externally_at is null
      and c.ends_at<=now()+interval '7 days'
      and not exists(select 1 from private.eva_clinic_courtesy_expiry_alerts a where a.courtesy_id=c.id and a.ends_at=c.ends_at)
    order by c.ends_at,c.id limit 500
  loop
    insert into private.eva_clinic_courtesy_expiry_alerts(courtesy_id,empresa_id,product_id,client_id,ends_at)
    values(k.id,k.empresa_id,k.product_id,k.client_id,k.ends_at) on conflict(courtesy_id,ends_at) do nothing;
    get diagnostics n=row_count;
    if n=0 then continue; end if;
    v_alerts:=v_alerts+1;
    -- Item da Diretoria (C-Level lê eva_data_quality_issues). Só ids e datas.
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(k.empresa_id,k.product_id,'clinic.courtesy',k.id,'clinic_courtesy_ending_soon','WARNING',
      jsonb_build_object('clientId',k.client_id,'courtesyId',k.id,'endsAt',k.ends_at,
        'lastDay',private.eva_clinic_courtesy_last_day(k.ends_at),
        'effectiveEndsAt',private.eva_clinic_courtesy_effective_end(k),
        'action','Cortesia vence em até 7 dias. Decidir na ficha do cliente: estender, encerrar, converter em cobrança ou marcar "paga por fora (sem cobrança pela Eva)".',
        'externalEffects',false))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do update set evidence=excluded.evidence,detected_at=now();
  end loop;
  -- O direito do PA acompanha o fim efetivo (cortesia segurada pelo alerta ou paga por fora).
  for k in select c.* from private.eva_clinic_courtesies c
    where c.empresa_id=p_empresa and c.product_id=p_product and c.status='ATIVA'
      and (c.paid_externally_at is not null or c.ends_at<=now()+interval '8 days')
    order by c.ends_at,c.id limit 500
  loop
    st:=private.eva_patient_plan_financial_state(p_empresa,p_product,k.client_id);
    if st->>'clinicCourtesyId' is distinct from k.id::text or st->>'financialStatus' is distinct from 'PAGANTE'
      or st->>'coverageUntil' is null then continue; end if;
    update public.eva_clinic_entitlements set valid_until=(st->>'coverageUntil')::timestamptz,updated_at=now()
      where empresa_id=k.empresa_id and source_ref='clinic-courtesy:'||k.id::text and status='ACTIVE'
        and valid_until is distinct from (st->>'coverageUntil')::timestamptz;
    get diagnostics n=row_count;
    v_synced:=v_synced+n;
  end loop;
  return jsonb_build_object('alerts',v_alerts,'entitlementsSynced',v_synced);
end; $$;
revoke all on function private.eva_clinic_courtesy_expiry_sweep(uuid,uuid) from public,anon,authenticated,service_role;

-- 6. Diretoria: "paga por fora (sem cobrança pela Eva)", um paciente por vez.
-- SECURITY DEFINER (justificativa): grava em private.eva_clinic_courtesies, no ledger da cortesia e
-- na fila da LSX (schema private, sem GRANT). Autoriza dentro (Diretoria:
-- private.eva_patient_principal_assert). EXECUTE só para authenticated.
create function public.eva_clinic_courtesy_paid_externally_set(p_empresa uuid,p_client_id uuid,p_enabled boolean,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); k private.eva_clinic_courtesies;
  v_after private.eva_clinic_courtesies; v_command uuid; v_before text; v_event uuid; v_lsx text; st jsonb;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  if p_enabled is null or p_client_id is null then raise exception 'clinic_courtesy_action_required' using errcode='22023'; end if;
  if not exists(select 1 from public.crm_leads where id=p_client_id and empresa_id=p_empresa) then
    raise exception 'clinic_courtesy_not_found' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-courtesy:'||p_client_id::text,0));
  k:=private.eva_clinic_courtesy_current(p_empresa,v_product,p_client_id);
  if k.id is null or k.status<>'ATIVA' then raise exception 'clinic_courtesy_not_active' using errcode='22023'; end if;
  k:=private.eva_clinic_courtesy_lock(p_empresa,v_product,k.id);
  if (k.paid_externally_at is not null)=p_enabled then
    return private.eva_clinic_courtesy_view(k)||jsonb_build_object('outcome','UNCHANGED','replayed',true,'externalEffects',false);
  end if;
  v_before:=public.eva_client_status_resolve(p_empresa,p_client_id)->>'status';
  v_command:=private.eva_clinic_courtesy_command(p_empresa,v_product,k.id,
    case when p_enabled then 'paid_externally' else 'paid_externally_off' end,'CLEVEL_DECISION',
    jsonb_build_object('clientId',k.client_id,'paidExternally',p_enabled,'reason',btrim(p_reason)));
  update private.eva_clinic_courtesies set paid_externally_at=case when p_enabled then now() end,
    paid_externally_by_user_id=case when p_enabled then auth.uid() end,
    paid_externally_reason=case when p_enabled then btrim(p_reason) end
    where id=k.id returning * into v_after;
  perform private.eva_clinic_courtesy_log(k,v_after,case when p_enabled then 'PAID_EXTERNALLY' else 'PAID_EXTERNALLY_OFF' end,p_reason,v_command);
  -- O direito do PA segue a nova cobertura; o alerta de vencimento deixa de valer enquanto paga por fora.
  st:=private.eva_patient_plan_financial_state(p_empresa,v_product,p_client_id);
  if st->>'clinicCourtesyId'=k.id::text and st->>'financialStatus'='PAGANTE' then
    update public.eva_clinic_entitlements set valid_until=(st->>'coverageUntil')::timestamptz,updated_at=now()
      where empresa_id=k.empresa_id and source_ref='clinic-courtesy:'||k.id::text and status='ACTIVE';
  end if;
  if p_enabled and exists(select 1 from public.eva_data_quality_issues o where o.empresa_id=p_empresa
      and o.entity_type='clinic.courtesy' and o.entity_id=k.id and o.issue_code='clinic_courtesy_ending_soon' and o.status='OPEN') then
    -- A chave única inclui o status: o RESOLVED antigo dá lugar ao novo (fica o mais recente).
    delete from public.eva_data_quality_issues where empresa_id=p_empresa and entity_type='clinic.courtesy' and entity_id=k.id
      and issue_code='clinic_courtesy_ending_soon' and status='RESOLVED';
    update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
      where empresa_id=p_empresa and entity_type='clinic.courtesy' and entity_id=k.id and issue_code='clinic_courtesy_ending_soon'
        and status='OPEN';
  end if;
  v_event:=private.eva_clinic_courtesy_canonical_event(p_empresa,v_product,p_client_id,
    case when p_enabled then 'courtesy.paid_externally' else 'courtesy.paid_externally_off' end,
    jsonb_build_object('courtesy_id',k.id,'ends_at',k.ends_at));
  perform private.eva_client_status_record_change(p_empresa,p_client_id,v_before,v_event,'diretoria');
  v_lsx:=private.eva_clinic_courtesy_lsx_enqueue(p_empresa,v_product,p_client_id,'CLEVEL',auth.uid());
  return private.eva_clinic_courtesy_view(v_after)||jsonb_build_object('outcome',case when p_enabled then 'PAID_EXTERNALLY' else 'PAID_EXTERNALLY_OFF' end,
    'lsx',v_lsx,'replayed',false,'chargeCreated',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_paid_externally_set(uuid,uuid,boolean,text) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_paid_externally_set(uuid,uuid,boolean,text) to authenticated;

-- 7. Remendos por trecho exato (dono, ACL, DEFINER e search_path iguais).
create function private.eva_clinic_courtesy_alerta_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_courtesy_alerta_patch_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_courtesy_alerta_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_courtesy_alerta_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Ligar de novo quem está segurado pelo alerta ou paga por fora devolve EXISTING (não encerra).
select private.eva_clinic_courtesy_alerta_patch('public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)',
 $old$      if k.status='ATIVA' and k.ends_at>now() then$old$,
 $new$      if k.status='ATIVA' and coalesce(private.eva_clinic_courtesy_effective_end(k)>now(),true) then$new$);

-- O worker da fila da LSX (a cada 60 s) emite os alertas antes de varrer os vencimentos.
select private.eva_clinic_courtesy_alerta_patch('public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer)',
 $old$  for v_sweep in$old$,
 $new$  perform private.eva_clinic_courtesy_expiry_sweep(p_empresa_id,p_product_id);
  for v_sweep in$new$);

-- Status do cliente: a paga por fora aparece no detail (continua CORTESIA).
select private.eva_clinic_courtesy_alerta_patch('public.eva_client_status_resolve(uuid,uuid)',
 $old$'courtesy_until',v_courtesy_until,$old$,
 $new$'courtesy_until',v_courtesy_until,'courtesy_paid_externally',case when st->>'courtesyPaidExternally'='true' then true end,$new$);

drop function private.eva_clinic_courtesy_alerta_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
