-- Trem vender, frente cobranca (2.4-D): evento do Asaas sem correlação não fica mais parado para
-- sempre em PENDING_PROCESSING. Flag nova eva.asaas_evento_sem_correlacao, desligada.
--
-- Hoje o seletor do escopo só pega o evento que casa com correlação ou assinatura
-- (eva_finance_asaas_inbox_scope_matches). O resto nunca é lido, e o alerta de cobrança travada só
-- olha HELD. Foi assim que um pagamento de R$ 45 ficou fora do razão sem aviso.
--
-- Com a flag ligada, depois do processador canônico e sob a mesma trava:
--   1. Evento da empresa e da conta do escopo, parado há mais de 1 hora, que não casa com nada vira
--      HELD. A hora é a mesma do PENDING_STALE da conciliação e dá tempo ao checkout de gravar a
--      correlação. Ficam de fora: cobrança da fila de contrato (multa, fatura pós-paga), assinatura
--      de produto (têm processador próprio) e órfão ainda em espera.
--   2. Motivo. Com subscriptionId: canonical_subscription_missing, que a adoção de órfã já lê. Sem:
--      asaas_event_uncorrelated, motivo novo. O motivo canonical_correlation_missing_or_mismatched
--      não serve: a conciliação o classifica como NOT_EVA_CHARGE, fora de divergences, e o dinheiro
--      sumiria do relatório diário. Os dois motivos usados aqui seguem como divergência HELD.
--   3. Se a correlação chegar depois, o evento volta sozinho para a fila e o alerta fecha.
--   4. O alerta de cobrança travada passa a ver esses dois motivos e subscription_period_conflict,
--      exceto evento OBSERVE (aviso de cobrança criada ou visualizada, sem dinheiro). Com a flag, o
--      alerta roda mesmo com eva.asaas_eventos_informativos desligada.
--
-- Nada é baixado aqui: o dinheiro continua só no processador canônico. Nenhum provedor é chamado e
-- ninguém recebe mensagem. Empresa, produto e conta vêm do escopo do servidor, nunca do payload.
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam a caixa do Asaas no schema private, sem
-- grant para papéis da API; search_path vazio e EXECUTE revogado de todos. O seletor mantém a
-- assinatura, a checagem de service_role e o GRANT de 20261107110000. Migration só aditiva.
--
-- dono: a Diretoria liga eva.asaas_evento_sem_correlacao por empresa depois de conferir a caixa.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.asaas_evento_sem_correlacao', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function private.eva_finance_asaas_inbox_uncorrelated_hold(p_empresa uuid, p_product uuid,
  p_account_ref text, p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_scope jsonb; v_released integer := 0; v_held integer := 0; v_ids uuid[];
begin
  if p_empresa is null or p_product is null or p_account_ref is null or p_limit is null
     or p_limit not between 1 and 500 then
    raise exception 'asaas_uncorrelated_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_evento_sem_correlacao') then
    return jsonb_build_object('reason', 'flag_off', 'externalEffects', false);
  end if;
  v_scope := jsonb_build_object('empresaId', p_empresa, 'productId', p_product, 'accountRef', p_account_ref);

  -- A correlação chegou depois: devolve à fila e fecha o alerta.
  with released as (
    select i.id from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref
       and i.status = 'HELD' and i.hold_reason = 'asaas_event_uncorrelated'
       and (private.eva_finance_asaas_inbox_scope_matches(i, v_scope)
         or exists (select 1 from private.eva_finance_contract_provider_charges k
                     where k.empresa_id = i.empresa_id and k.account_ref = i.account_ref
                       and k.provider_payment_id = i.normalized_event->>'paymentId')
         or exists (select 1 from private.eva_product_subscriptions s
                     where s.account_ref = i.account_ref
                       and s.first_payment_id = i.normalized_event->>'paymentId'))
     order by i.received_at, i.id
     for update of i skip locked
     limit p_limit
  ), updated as (
    update private.eva_finance_asaas_event_inbox i
       set status = 'PENDING_PROCESSING', hold_reason = null
      from released where i.id = released.id
    returning i.id
  )
  select coalesce(array_agg(id), array[]::uuid[]) into v_ids from updated;
  v_released := cardinality(v_ids);
  if v_released > 0 then
    update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
     where empresa_id = p_empresa and entity_type = 'finance.asaas_event_inbox' and entity_id = any(v_ids)
       and issue_code = 'cobranca_travada' and status = 'OPEN';
  end if;

  with candidates as (
    select i.id from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref
       and i.status = 'PENDING_PROCESSING'
       and i.received_at < now() - interval '1 hour'
       and not private.eva_finance_asaas_inbox_scope_matches(i, v_scope)
       and not exists (select 1 from private.eva_finance_contract_provider_charges k
                        where k.empresa_id = i.empresa_id and k.account_ref = i.account_ref
                          and k.provider_payment_id = i.normalized_event->>'paymentId')
       and not exists (select 1 from private.eva_product_subscriptions s
                        where s.account_ref = i.account_ref
                          and (s.provider_subscription_id = i.normalized_event->>'subscriptionId'
                            or s.first_payment_id = i.normalized_event->>'paymentId'))
       and not exists (select 1 from private.eva_finance_asaas_inbox_waits w
                        where w.inbox_id = i.id and w.status = 'WAITING')
     order by i.received_at, i.id
     for update of i skip locked
     limit p_limit
  )
  update private.eva_finance_asaas_event_inbox i
     set status = 'HELD',
         hold_reason = case when coalesce(i.normalized_event->>'subscriptionId', '') <> ''
           then 'canonical_subscription_missing' else 'asaas_event_uncorrelated' end
    from candidates where i.id = candidates.id;
  get diagnostics v_held = row_count;
  return jsonb_build_object('held', v_held, 'released', v_released, 'externalEffects', false);
end; $$;
revoke all on function private.eva_finance_asaas_inbox_uncorrelated_hold(uuid, uuid, text, integer)
  from public, anon, authenticated, service_role;

-- Igual ao de 20261031230200, mais os dois motivos de evento sem correlação.
create or replace function private.eva_finance_asaas_inbox_stuck_alerts(p_empresa uuid, p_product uuid, p_account_ref text)
returns integer language plpgsql security definer set search_path='' as $$
declare r record; v_count integer := 0;
begin
  for r in
    select i.id, i.hold_reason, i.normalized_event->>'eventType' as event_type, i.normalized_event->>'paymentId' as payment_id
      from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref and i.status = 'HELD'
       and (i.hold_reason like 'processing_failed_%' or i.hold_reason in ('canonical_correlation_missing_or_mismatched',
         'commercial_correlation_not_receivable', 'amount_exceeds_installment_balance', 'partial_receipt_requires_reconciliation',
         'payment_identity_conflict', 'tax_policy_or_provider_net_missing', 'received_after_cancellation_refund_required',
         'refund_requires_verified_full_receipt')
         -- Cobrança restaurada ou alterada no Asaas: uma pessoa confere a parcela.
         or (i.hold_reason = 'event_not_payment_received'
             and i.normalized_event->>'eventType' in ('PAYMENT_RESTORED', 'PAYMENT_UPDATED'))
         -- 20261109110000: evento sem correlação. Só com a flag, e nunca aviso sem dinheiro.
         -- subscription_period_conflict: cobrança fora do ciclo, inclusive a do ciclo antigo (20261109110004).
         or (i.hold_reason in ('asaas_event_uncorrelated', 'canonical_subscription_missing', 'subscription_period_conflict')
             and i.normalized_event->>'category' is distinct from 'OBSERVE'
             and private.eva_chips_flag(p_empresa, 'eva.asaas_evento_sem_correlacao')))
     order by i.received_at limit 100
  loop
    if private.eva_cobranca_travada(p_empresa, p_product, 'finance.asaas_event_inbox', r.id, 'evento_asaas_retido',
        jsonb_build_object('holdReason', r.hold_reason, 'eventType', r.event_type, 'paymentId', r.payment_id)) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_inbox_stuck_alerts(uuid, uuid, text)
  from public, anon, authenticated, service_role;

-- Igual ao de 20261107110000 com a flag desligada (mesmo recibo); o passo novo roda sob a mesma trava.
create or replace function public.eva_finance_asaas_payment_inbox_process_scoped(
 p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 25
) returns jsonb language plpgsql security definer set search_path='' as $$
declare previous_scope text:=current_setting('eva.asaas_inbox_scope',true); result jsonb;
 v_orphan boolean; v_info boolean; v_dono boolean; v_card boolean; v_chargeback boolean; v_uncorrelated boolean;
 v_locked boolean:=false; v_orphans jsonb; v_ignored integer; v_lifted integer;
begin
 if auth.role() is distinct from 'service_role' then
  raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  or p_product_id is distinct from '60b8234a-cc43-4976-81ed-2919b3fde541'::uuid
  or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end if;
 if p_limit is null or p_limit not between 1 and 100 then
  raise exception 'Invalid inbox worker limit' using errcode='22023'; end if;
 -- Do not erase an invalid preexisting context and silently fall back to the
 -- legacy authority. accountRef itself is resolved/attested by the Edge/runner.
 perform private.eva_finance_asaas_worker_scope();
 v_orphan:=private.eva_chips_flag(p_empresa_id,'eva.asaas_assinatura_orfa');
 v_info:=private.eva_chips_flag(p_empresa_id,'eva.asaas_eventos_informativos');
 v_card:=private.eva_chips_flag(p_empresa_id,'eva.asaas_cartao_confirmado');
 v_chargeback:=private.eva_chips_flag(p_empresa_id,'eva.asaas_chargeback_avulsa');
 v_uncorrelated:=private.eva_chips_flag(p_empresa_id,'eva.asaas_evento_sem_correlacao');
 v_dono:=private.eva_chips_flag(p_empresa_id,'eva.cobranca_regras_dono')
   and private.eva_chips_flag(p_empresa_id,'eva.cobranca_cancelamento_automatico');
 if v_orphan or v_info or v_dono or v_card or v_chargeback or v_uncorrelated then
  v_locked:=pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended('finance:asaas_payment_inbox_process',0));
 end if;
 if v_locked and v_orphan then
  v_orphans:=private.eva_finance_asaas_orphans_run(p_empresa_id,p_product_id,p_account_ref,p_limit);
 end if;
 perform set_config('eva.asaas_inbox_scope',jsonb_build_object(
  'empresaId',p_empresa_id,'productId',p_product_id,'accountRef',p_account_ref)::text,true);
 begin
  result:=public.eva_finance_asaas_payment_inbox_process(p_limit);
 exception when others then
  perform set_config('eva.asaas_inbox_scope',coalesce(previous_scope,''),true);
  raise;
 end;
 perform set_config('eva.asaas_inbox_scope',coalesce(previous_scope,''),true);
 if v_locked and v_chargeback then
  result:=result||jsonb_build_object('chargeback',
   private.eva_finance_asaas_inbox_chargeback(p_empresa_id,p_account_ref,100));
 end if;
 if v_locked and v_card then
  result:=result||jsonb_build_object('receivedAfterConfirmed',
   private.eva_finance_asaas_inbox_card_received(p_empresa_id,p_account_ref));
 end if;
 if v_locked and v_uncorrelated then
  result:=result||jsonb_build_object('uncorrelated',
   private.eva_finance_asaas_inbox_uncorrelated_hold(p_empresa_id,p_product_id,p_account_ref,100));
 end if;
 if v_locked and v_info then
  v_ignored:=private.eva_finance_asaas_inbox_informational(p_empresa_id,p_account_ref,200);
  result:=result||jsonb_build_object('informational',v_ignored);
 end if;
 if v_locked and (v_info or v_uncorrelated) then
  result:=result||jsonb_build_object('stuckAlerts',
   private.eva_finance_asaas_inbox_stuck_alerts(p_empresa_id,p_product_id,p_account_ref));
 end if;
 if v_locked and v_dono then
  v_lifted:=private.eva_billing_nonpayment_lift_paid(p_empresa_id,public.eva_today());
  result:=result||jsonb_build_object('suspensionsLifted',v_lifted);
 end if;
 if v_orphans is not null then result:=result||jsonb_build_object('orphans',v_orphans); end if;
 return result;
end; $$;
revoke all on function public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)
 from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer) to service_role;

notify pgrst, 'reload schema';
commit;
