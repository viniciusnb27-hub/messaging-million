-- Forward-fix (29/10, teste real do dono): mais eventos do Asaas que não pedem ninguém saem do HELD.
-- Mesma regra e mesma flag de 20261031230200 (eva.asaas_eventos_informativos), só a lista cresce:
--   * PAYMENT_UPDATED e PAYMENT_CHECKOUT_VIEWED que chegam DEPOIS de a mesma cobrança já ter sido
--     baixada (PAYMENT_RECEIVED ou, com o cartão, PAYMENT_CONFIRMED em PROCESSED) viram IGNORED,
--     sem alerta. Antes de baixada, o UPDATED segue HELD com alerta de cobrança travada (pode trocar
--     valor ou vencimento), como antes.
--   * PAYMENT_CREATED retido como contract_receivable_event_not_received (cobrança de multa ou de
--     fatura criada pela fila) é só o aviso de que a cobrança existe: vira IGNORED.
-- Pagamento, estorno, RESTORED e as recusas do cartão continuam fora. Nada muda com a flag desligada.
--
-- SECURITY DEFINER (justificativa): como em 20261031230200, lê e grava a caixa do Asaas (schema
-- private), sem EXECUTE para nenhum papel da API. Migration só aditiva: create or replace com a mesma
-- assinatura.
begin;

create or replace function private.eva_finance_asaas_inbox_informational(p_empresa uuid, p_account_ref text, p_limit integer)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  if p_empresa is null or p_account_ref is null or p_limit is null or p_limit not between 1 and 500 then
    raise exception 'asaas_informational_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_eventos_informativos') then return 0; end if;
  with candidates as (
    select i.id from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref and i.status = 'HELD'
       and i.normalized_event->>'category' = 'OBSERVE'
       and (
         -- 20261031230200: informativos já registrados.
         (i.hold_reason in ('event_not_payment_received', 'subscription_state_recorded_no_financial_posting')
          and i.normalized_event->>'eventType' in ('PAYMENT_CREATED', 'PAYMENT_OVERDUE',
            'PAYMENT_DELETED', 'PAYMENT_BANK_SLIP_VIEWED', 'PAYMENT_CHECKOUT_VIEWED')
          -- Vencida/apagada: só depois de a marcação da parcela ter lido o evento.
          and (i.normalized_event->>'eventType' not in ('PAYMENT_OVERDUE', 'PAYMENT_DELETED')
               or exists (select 1 from private.eva_finance_asaas_installment_events e where e.inbox_id = i.id)))
         -- 20261031240000: alteração da cobrança depois de ela já ter sido baixada.
         or (i.hold_reason = 'event_not_payment_received'
             and i.normalized_event->>'eventType' = 'PAYMENT_UPDATED'
             and exists (select 1 from private.eva_finance_asaas_event_inbox paid
                          where paid.empresa_id = i.empresa_id and paid.account_ref = i.account_ref
                            and paid.status = 'PROCESSED'
                            and paid.normalized_event->>'paymentId' = i.normalized_event->>'paymentId'
                            and paid.normalized_event->>'eventType' in ('PAYMENT_RECEIVED', 'PAYMENT_CONFIRMED')))
         -- 20261031240000: aviso de cobrança criada pela fila (multa, fatura pós-paga).
         or (i.hold_reason = 'contract_receivable_event_not_received'
             and i.normalized_event->>'eventType' = 'PAYMENT_CREATED'))
     order by i.received_at, i.id
     for update of i skip locked
     limit p_limit
  )
  update private.eva_finance_asaas_event_inbox i
     set status = 'IGNORED', hold_reason = 'informational:' || i.hold_reason, processed_at = now()
    from candidates where i.id = candidates.id;
  get diagnostics v_count = row_count;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_inbox_informational(uuid, text, integer)
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
