-- Pré-pago: "Coberto até" segue os meses pagos encadeados (dono, aprovado em 2026-10-29).
-- Reimplementa só a parte (a) do PR #607 (era 20261022040000) sobre o main de 2026-10-29.
--
-- Já no main e mantido como está:
--   * sem carência: o estado financeiro deixa de ser PAGANTE no instante em que
--     o período pago termina (00:00 de São Paulo do próximo vencimento);
--   * renovação paga adiantada cobre o próprio período inteiro
--     (private.eva_patient_plan_period_entitlement, 20261024220000). A cópia de
--     #607 dessa função NÃO é aplicada: o main já tem versão mais nova.
--
-- O que muda aqui: coverageUntil olhava só o direito (entitlement) válido agora.
-- Com a renovação já paga, a data mostrada no portal e a validade enviada à
-- clínica parceira (plan_expiry_date) só pulavam para o mês seguinte depois da
-- meia-noite e da próxima rodada da conciliação. Agora coverageUntil segue a
-- cadeia de períodos pagos contíguos do mesmo contrato (no máximo 24 saltos),
-- com as mesmas regras do cálculo de base (pagamento confirmado, direito PA
-- ACTIVE do próprio beneficiário, sem período cancelado/estornado).
--
-- Nova camada mais externa, por cima da cortesia de C-Level (20261029460000).
-- Ordem da cadeia depois desta migration (de fora para dentro):
--   paid_chain -> before_paid_chain (cortesia C-Level) -> before_clevel (degustação)
--   -> before_degustacao (upgrade/anual) -> before_upgrade (cortesia 30 dias) -> ...
-- Só age em plano próprio pago: PAGANTE, com contrato, com coverageUntil, sem
-- billingMode (cortesia, cortesia C-Level, equipe interna, degustação e
-- pós-pago sempre trazem billingMode) e sem cancelamento agendado (a carência do
-- cancelamento tem regra própria, 20261019140100). ATRASADO, CANCELADO e
-- PENDENTE passam intactos. Sem salto, devolve o estado exatamente como veio
-- (mesma versão). Com salto, a versão muda para a conciliação reenviar a validade.
--
-- Trem 47 (revisão): atrás da flag NOVA eva.cobertura_paga_encadeada (desligada, por empresa).
-- Desligada, o estado sai exatamente como o da camada de dentro: nada muda e nada novo vai à
-- clínica parceira. Sem chamada a provedor, sem gravação de linhas.
begin;

-- dono: a Diretoria liga eva.cobertura_paga_encadeada por empresa; ao ligar, a conciliação clínica pode
-- reenviar a validade (plan_expiry_date) de quem já pagou a renovação.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.cobertura_paga_encadeada', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_paid_chain;
revoke all on function private.eva_patient_plan_financial_state_before_paid_chain(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): como todas as camadas do estado financeiro, lê contratos,
-- pagamentos e direitos clínicos em tabelas privadas para quem chama pelo servidor; sem
-- EXECUTE para nenhum papel da API (só as RPCs DEFINER que já chamavam a camada anterior).
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_paid_chain(p_empresa_id,p_product_id,p_client_id);
  coverage timestamptz; next_until timestamptz; hops integer:=0;
begin
  if state->>'financialStatus' is distinct from 'PAGANTE' or state->>'contractId' is null
    or state->>'coverageUntil' is null or state ? 'billingMode' or state ? 'cancellationScheduled'
    or not private.eva_chips_flag(p_empresa_id, 'eva.cobertura_paga_encadeada') then
    return state;
  end if;
  coverage:=(state->>'coverageUntil')::timestamptz;
  -- Limitado: no máximo 24 meses pagos à frente.
  while hops<24 loop
    select max(ent.valid_until) into next_until from public.eva_clinic_entitlements ent
      join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
      join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
      join public.eva_finance_installments n on n.id=pay.installment_id
        and n.contract_id=(state->>'contractId')::uuid and n.empresa_id=p_empresa_id
      where ent.empresa_id=p_empresa_id and ent.product_id=p_product_id and ent.client_id=p_client_id
        and ent.status='ACTIVE' and ent.entitlement_type='PA'
        and ent.valid_from<=coverage and ent.valid_until>coverage
        and not exists(select 1 from private.eva_patient_plan_subscription_periods bad
          where bad.installment_id=n.id and bad.status in ('CANCELLED','REFUNDED','CHARGEBACK'));
    exit when next_until is null;
    coverage:=next_until; hops:=hops+1;
  end loop;
  if hops=0 then return state; end if;
  return state||jsonb_build_object('coverageUntil',coverage,
    'version',encode(extensions.digest((state->>'version')||':paid-chain:'||coverage,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

notify pgrst, 'reload schema';
commit;
