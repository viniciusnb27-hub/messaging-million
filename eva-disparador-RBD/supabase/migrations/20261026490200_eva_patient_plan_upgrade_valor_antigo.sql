-- Upgrade pago com a assinatura do Asaas ainda no valor antigo: o paciente não vira inadimplente
-- pagando (revisão de 25/10, item 15).
--
-- Antes: aplicado o upgrade (20261024270500), a Eva passava a esperar o mensal novo na assinatura,
-- nas parcelas futuras já emitidas e nas correlações, mas o Asaas só muda o valor quando o worker
-- conclui a sincronização (provider_sync_status DONE, até 10 tentativas). Nesse intervalo o Asaas
-- cobra o mensal antigo, o recebimento ficava retido (HELD) por valor divergente, a parcela vencia
-- e o titular virava INADIMPLENTE (e, com a carência de 20261026490000, SUSPENSO) pagando.
--
-- Agora:
-- * Enquanto algum upgrade APLICADO da assinatura não tiver provider_sync_status DONE, um
--   recebimento (categoria RECEIVED) exatamente no mensal antigo desse upgrade é aceito: a parcela
--   e a correlação daquele ciclo voltam ao valor que o Asaas cobrou, o recebimento é lançado e o
--   ciclo cobre o titular. A diferença não é cobrada pela Eva: vira item para a Diretoria
--   (patient_plan_upgrade_old_value_accepted, com a diferença em centavos). Eventos que não são
--   recebimento (criação, atualização) no valor antigo também deixam de ser retidos, sem mudar a
--   parcela.
-- * Alerta antes das 10 tentativas: a partir da 3ª tentativa sem DONE abre
--   patient_plan_upgrade_subscription_sync_delayed (ERROR); REVIEW abre
--   patient_plan_upgrade_subscription_value_review; DONE fecha o atraso. Os dois aparecem no
--   painel de saúde (item crítico finance:upgrade_sync_delayed), junto com os alertas de
--   vencimento da cortesia (courtesy:ending_soon, 20261026490100).
-- Sem chamada ao Asaas, segredo ou cobrança nova.
begin;

-- Valor antigo aceitável para a assinatura (algum upgrade aplicado ainda sem DONE).
-- Sem EXECUTE para os papéis da API: só o processamento DEFINER do inbox a chama.
create function private.eva_patient_plan_upgrade_old_value_ok(p_subscription uuid,p_amount bigint)
returns boolean language sql stable set search_path='' as $$
  select coalesce(p_amount>0,false) and exists(select 1 from private.eva_patient_plan_upgrades u
    where u.subscription_id=p_subscription and u.status='APPLIED' and u.provider_sync_status is distinct from 'DONE'
      and u.from_monthly_cents=p_amount);
$$;
revoke all on function private.eva_patient_plan_upgrade_old_value_ok(uuid,bigint) from public,anon,authenticated,service_role;

-- Recebimento no mensal antigo: a parcela e a correlação do ciclo voltam ao valor cobrado pelo
-- Asaas. Só parcela em aberto, sem pagamento confirmado, que o upgrade levou ao mensal novo.
-- Sem EXECUTE para os papéis da API: roda dentro de private.eva_patient_plan_subscription_inbox.
create function private.eva_patient_plan_upgrade_accept_old_value(p_subscription uuid,p_period uuid,p_inbox uuid)
returns void language plpgsql set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; p private.eva_patient_plan_subscription_periods;
  n public.eva_finance_installments; u private.eva_patient_plan_upgrades; v_gross bigint;
begin
  select * into i from private.eva_finance_asaas_event_inbox where id=p_inbox;
  if i.id is null or i.normalized_event->>'category' is distinct from 'RECEIVED'
    or coalesce(i.normalized_event->>'grossAmountCents','') !~ '^[1-9][0-9]{0,14}$' then return; end if;
  v_gross:=(i.normalized_event->>'grossAmountCents')::bigint;
  select * into p from private.eva_patient_plan_subscription_periods where id=p_period and subscription_id=p_subscription;
  if p.id is null then return; end if;
  select * into n from public.eva_finance_installments where id=p.installment_id for update;
  if n.id is null or n.amount_cents=v_gross or n.status not in ('pending','overdue') then return; end if;
  if exists(select 1 from public.eva_finance_payments pay where pay.installment_id=n.id and pay.status='confirmed') then return; end if;
  select * into u from private.eva_patient_plan_upgrades x
    where x.subscription_id=p_subscription and x.status='APPLIED' and x.provider_sync_status is distinct from 'DONE'
      and x.from_monthly_cents=v_gross and x.to_monthly_cents>=n.amount_cents
    order by x.applied_at desc,x.id desc limit 1;
  if u.id is null then return; end if;
  update public.eva_finance_installments set amount_cents=v_gross,updated_at=now() where id=n.id;
  update private.eva_finance_asaas_payment_correlations set expected_amount_cents=v_gross
    where installment_id=n.id and expected_amount_cents=n.amount_cents;
  perform private.eva_patient_plan_subscription_record(p_subscription,'upgrade-old-value-accepted',
    jsonb_build_object('upgradeId',u.id,'installmentId',n.id,'receivedCents',v_gross,'expectedCents',n.amount_cents,'inboxId',i.id));
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(u.empresa_id,u.product_id,'patient.plan.upgrade',u.id,'patient_plan_upgrade_old_value_accepted','WARNING',
    jsonb_build_object('contractId',u.contract_id,'installmentId',n.id,'receivedCents',v_gross,'newMonthlyCents',n.amount_cents,
      'differenceCents',n.amount_cents-v_gross,'providerSyncStatus',u.provider_sync_status,
      'action','O Asaas cobrou o mensal antigo porque a assinatura ainda não foi atualizada. O ciclo foi aceito; a diferença não foi cobrada pela Eva.',
      'externalEffects',false))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do update set evidence=excluded.evidence,detected_at=now();
end; $$;
revoke all on function private.eva_patient_plan_upgrade_accept_old_value(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Alerta antes das 10 tentativas (o claim põe REVIEW na 10ª). Gatilho sem DEFINER: quem atualiza
-- a tabela já é uma função DEFINER do worker.
create function private.eva_patient_plan_upgrade_sync_alert()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.status<>'APPLIED' or new.provider_sync_status is null then return new; end if;
  if new.provider_sync_status='DONE' then
    if exists(select 1 from public.eva_data_quality_issues o where o.empresa_id=new.empresa_id and o.entity_type='patient.plan.upgrade'
        and o.entity_id=new.id and o.issue_code='patient_plan_upgrade_subscription_sync_delayed' and o.status='OPEN') then
      delete from public.eva_data_quality_issues where empresa_id=new.empresa_id and entity_type='patient.plan.upgrade'
        and entity_id=new.id and issue_code='patient_plan_upgrade_subscription_sync_delayed' and status='RESOLVED';
      update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
        where empresa_id=new.empresa_id and entity_type='patient.plan.upgrade' and entity_id=new.id
          and issue_code='patient_plan_upgrade_subscription_sync_delayed' and status='OPEN';
    end if;
  elsif new.provider_sync_status='REVIEW' then
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(new.empresa_id,new.product_id,'patient.plan.upgrade',new.id,'patient_plan_upgrade_subscription_value_review','ERROR',
      jsonb_build_object('contractId',new.contract_id,'subscriptionId',new.subscription_id,'attempts',new.provider_attempts,
        'errorCode',new.provider_error_code,
        'action','A assinatura do Asaas não foi atualizada para o mensal novo. Atualizar o valor no Asaas e conferir as cobranças pendentes.'))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  elsif new.provider_attempts>=3 and new.provider_attempts is distinct from old.provider_attempts then
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(new.empresa_id,new.product_id,'patient.plan.upgrade',new.id,'patient_plan_upgrade_subscription_sync_delayed','ERROR',
      jsonb_build_object('contractId',new.contract_id,'subscriptionId',new.subscription_id,'attempts',new.provider_attempts,
        'maxAttempts',10,'errorCode',new.provider_error_code,
        'action','A atualização do valor da assinatura no Asaas está falhando. Enquanto isso o Asaas cobra o mensal antigo e a Eva aceita.'))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do update set evidence=excluded.evidence,detected_at=now();
  end if;
  return new;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_sync_alert() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_upgrade_sync_alert
  after update of provider_attempts,provider_sync_status on private.eva_patient_plan_upgrades
  for each row execute function private.eva_patient_plan_upgrade_sync_alert();

-- Remendos do inbox da assinatura (trecho exato; dono, ACL, DEFINER e search_path iguais).
create function private.eva_patient_plan_upgrade_valor_antigo_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'patient_plan_upgrade_valor_antigo_patch_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'patient_plan_upgrade_valor_antigo_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_upgrade_valor_antigo_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- O valor antigo de um upgrade ainda sem DONE não é divergência da assinatura.
select private.eva_patient_plan_upgrade_valor_antigo_patch('private.eva_patient_plan_subscription_inbox(uuid)',
 $old$   and not exists(select 1 from private.eva_patient_plan_subscription_periods op$old$,
 $new$   and not private.eva_patient_plan_upgrade_old_value_ok(s.id,(i.normalized_event->>'grossAmountCents')::bigint)
   and not exists(select 1 from private.eva_patient_plan_subscription_periods op$new$);

-- Recebido no valor antigo: o ciclo volta ao valor cobrado antes do lançamento.
select private.eva_patient_plan_upgrade_valor_antigo_patch('private.eva_patient_plan_subscription_inbox(uuid)',
 $old$ select * into strict p from private.eva_patient_plan_subscription_periods where id=period_id for update;$old$,
 $new$ perform private.eva_patient_plan_upgrade_accept_old_value(s.id,period_id,i.id);
 select * into strict p from private.eva_patient_plan_subscription_periods where id=period_id for update;$new$);

drop function private.eva_patient_plan_upgrade_valor_antigo_patch(regprocedure,text,text);

-- Painel de saúde: vencimento de cortesia e atraso na atualização do Asaas viram itens críticos
-- (o ciclo de alerta do dono já lê "critical").
alter function private.eva_system_health_signals() rename to eva_system_health_signals_before_revisao_20261025;
revoke all on function private.eva_system_health_signals_before_revisao_20261025() from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): lê public.eva_data_quality_issues de todas as empresas para o
-- painel do C-Level, como a versão anterior; sem EXECUTE para nenhum papel da API.
create function private.eva_system_health_signals()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_signals jsonb := private.eva_system_health_signals_before_revisao_20261025();
  v_extra jsonb := '[]'::jsonb;
  v_courtesy bigint;
  v_upgrade bigint;
begin
  select
    count(*) filter (where i.issue_code = 'clinic_courtesy_ending_soon'),
    count(*) filter (where i.issue_code in ('patient_plan_upgrade_subscription_sync_delayed',
      'patient_plan_upgrade_subscription_value_review'))
  into v_courtesy, v_upgrade
  from public.eva_data_quality_issues i
  where i.status = 'OPEN'
    and i.issue_code in ('clinic_courtesy_ending_soon','patient_plan_upgrade_subscription_sync_delayed',
      'patient_plan_upgrade_subscription_value_review');

  if v_courtesy > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'courtesy:ending_soon',
      'label', 'Cortesia vence em até 7 dias: decidir na ficha (estender, encerrar, cobrar ou paga por fora)',
      'detail', jsonb_build_object('open', v_courtesy));
  end if;
  if v_upgrade > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'finance:upgrade_sync_delayed',
      'label', 'Assinatura do Asaas ainda no valor antigo depois do upgrade (conferir no Asaas)',
      'detail', jsonb_build_object('open', v_upgrade));
  end if;

  return v_signals
    || jsonb_build_object('critical', coalesce(v_signals->'critical','[]'::jsonb) || v_extra)
    || jsonb_build_object('revisao20261025', jsonb_build_object(
      'courtesyEndingSoon', v_courtesy, 'upgradeSyncDelayed', v_upgrade));
end;
$$;
revoke all on function private.eva_system_health_signals() from public,anon,authenticated,service_role;

notify pgrst,'reload schema';
commit;
