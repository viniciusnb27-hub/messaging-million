-- Pente fino (próximo lote), financeiro: chargeback em aberto segura o repasse da comissão.
--
-- Achado (pente-fino-20261109, "Próximo lote"): o chargeback de venda avulsa (20261107110000) suspende
-- o direito clínico e deixa o pagamento 'confirmed' durante a disputa. A comissão desse pagamento
-- continua 'earned' e a ordem aprovada continua saindo pelo banco (eva_bank_payout_claim): a Yatta
-- paga o vendedor por uma venda que pode voltar. Se a disputa for perdida, o PAYMENT_REFUNDED reverte
-- a comissão, mas o dinheiro já saiu e vira clawback.
--
-- O que muda (atrás de eva.bank_payout_chargeback_hold, DESLIGADA):
-- * private.eva_bank_payment_chargeback_open: o pagamento tem chargeback em aberto quando o último
--   evento de chargeback dele na caixa do Asaas é PAYMENT_CHARGEBACK_REQUESTED ou
--   PAYMENT_CHARGEBACK_DISPUTE. PAYMENT_AWAITING_CHARGEBACK_REVERSAL (disputa ganha) fecha. Disputa
--   perdida chega como PAYMENT_REFUNDED, que já reverte a comissão pelo caminho de sempre.
--   Vale com ou sem eva.asaas_chargeback_avulsa: lê só os eventos guardados, não o hold_reason.
-- * private.eva_bank_settlement_payable: igual à de 20261107130100, mais essa trava. A ordem fica
--   parada como 'commission_on_hold' (eva_bank_payout_parked_reason) e volta sozinha quando a disputa
--   é ganha. Nada é cancelado, revertido ou recalculado; nenhuma regra de comissão muda.
--
-- Sem a flag, o resultado é idêntico ao de hoje. Ordem já em 'processing'/'uncertain' não é tocada.
-- dono: a Diretoria liga eva.bank_payout_chargeback_hold por empresa (decisão do dono, pente fino).
-- Rollback: forward-fix (desligar a flag).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.bank_payout_chargeback_hold', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create index if not exists eva_finance_asaas_event_inbox_chargeback_payment_idx
  on private.eva_finance_asaas_event_inbox(empresa_id, (normalized_event->>'paymentId'), received_at desc)
  where normalized_event->>'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE',
    'PAYMENT_AWAITING_CHARGEBACK_REVERSAL');

create or replace function private.eva_bank_payment_chargeback_open(p_payment_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((
    select last_event.normalized_event->>'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE')
      from public.eva_finance_payments pay
      join lateral (
        select inbox.normalized_event
          from private.eva_finance_asaas_event_inbox inbox
         where inbox.empresa_id = pay.empresa_id
           and inbox.normalized_event->>'paymentId' = pay.provider_payment_id
           and inbox.normalized_event->>'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED',
             'PAYMENT_CHARGEBACK_DISPUTE', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL')
         order by inbox.received_at desc, inbox.id desc
         limit 1
      ) last_event on true
     where pay.id = p_payment_id
       and pay.provider = 'asaas'
       and pay.provider_payment_id is not null
  ), false);
$$;
revoke all on function private.eva_bank_payment_chargeback_open(uuid)
  from public, anon, authenticated, service_role;

-- Igual à de 20261107130100 mais a última condição.
create or replace function private.eva_bank_settlement_payable(p_settlement_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1
      from private.eva_sales_commission_settlements s
      left join private.eva_sales_commission_entitlements e on e.id = s.entitlement_id
     where s.id = p_settlement_id
       and s.status = 'earned'
       and s.reversed_at is null
       and not exists (
         select 1
           from private.eva_bank_bridge_failures f
          where f.resolved_at is null
            and (f.source_id = s.id or (f.action = 'contract_cancel' and f.source_id = e.contract_id))
       )
       -- 20261120100000: chargeback em aberto segura o repasse até a disputa fechar.
       and not (
         coalesce(private.eva_chips_flag(e.empresa_id, 'eva.bank_payout_chargeback_hold'), false)
         and private.eva_bank_payment_chargeback_open(s.payment_id)
       )
  );
$$;
revoke all on function private.eva_bank_settlement_payable(uuid)
  from public, anon, authenticated, service_role;

commit;
