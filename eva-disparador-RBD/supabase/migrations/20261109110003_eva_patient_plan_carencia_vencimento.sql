-- Trem vender, frente cobranca (2.4-F): o pronto atendimento não bloqueia mais à 00:00 do vencimento.
-- Flag nova eva.cobertura_carencia_vencimento, desligada.
--
-- Hoje o estado deixa de ser PAGANTE no instante em que o período pago termina (00:00 de São Paulo do
-- vencimento). A regra escrita é outra: "com 3 dias de atraso o plano aparece como SUSPENSO (sem PA)"
-- (docs/empresa/financeiro.md §4.4). Com vencimento em D, o cliente tem PA até o fim de D+2, e o
-- bloqueio começa à 00:00 de D+3. É a mesma conta de 20261031230300: no dia N de atraso, carência N-1.
--
-- Nova camada mais externa do estado financeiro, por cima de 20261031230100. Ordem (de fora para
-- dentro): carência -> paid_chain -> before_paid_chain -> ...
--
-- Só age em ATRASADO de mensalidade já paga ao menos uma vez, com contrato ativo. Não age em:
-- CANCELADO, PENDENTE, contrato suspenso pela régua, cortesia, pós-pago, cancelamento agendado e 1ª
-- cobrança nunca paga (antes do primeiro pagamento não existe atraso, §4.1).
--
-- O direito pode estar SUSPENDED: o PAYMENT_OVERDUE de D+1 passa por
-- eva_patient_plan_subscription_restrict. Por isso a camada lê o período pago, sem exigir ACTIVE.
-- Período estornado, cancelado ou em chargeback não dá carência, porque só RECEIVED conta.
--
-- Prazo: suspendDays da regra do dono. Com eva.cobranca_regras_dono desligada a regra antiga diz 15, e
-- aqui vale o 3 escrito, o menor dos dois.
--
-- Efeitos de ligar: coverageUntil passa a ser o fim da carência, e a versão muda, então a conciliação
-- clínica pode reenviar a validade à LSX. O status único do cliente segue PAGANTE nesses dias. A
-- régua não muda, porque lê as parcelas. O vídeo pelo WhatsApp (20261031240200) exige direito ACTIVE e
-- não ganha carência.
--
-- SECURITY DEFINER (justificativa): como todas as camadas do estado financeiro, lê contratos, pagamentos
-- e direitos em tabelas privadas para quem chama pelo servidor; search_path vazio e sem EXECUTE para
-- papéis da API. Sem chamada a provedor e sem gravação de linhas. Migration só aditiva.
--
-- dono: a Diretoria liga eva.cobertura_carencia_vencimento por empresa antes do primeiro vencimento real.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.cobertura_carencia_vencimento', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_grace;
revoke all on function private.eva_patient_plan_financial_state_before_grace(uuid,uuid,uuid)
  from public, anon, authenticated, service_role;

create function private.eva_patient_plan_financial_state(p_empresa_id uuid, p_product_id uuid, p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb := private.eva_patient_plan_financial_state_before_grace(p_empresa_id, p_product_id, p_client_id);
  v_contract public.eva_finance_contracts; v_rules jsonb; v_days integer; v_paid_until timestamptz; v_grace_until timestamptz;
begin
  if state->>'financialStatus' is distinct from 'ATRASADO' or state->>'contractId' is null
     or state ? 'billingMode' or state ? 'cancellationScheduled'
     or not private.eva_chips_flag(p_empresa_id, 'eva.cobertura_carencia_vencimento') then
    return state;
  end if;
  select * into v_contract from public.eva_finance_contracts
   where id = (state->>'contractId')::uuid and empresa_id = p_empresa_id;
  if v_contract.status is distinct from 'active' or v_contract.cancelled_at is not null then return state; end if;

  select max(ent.valid_until) into v_paid_until
    from public.eva_clinic_entitlements ent
    join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id = ent.id
    join public.eva_finance_payments pay on pay.id = receipt.payment_id and pay.status = 'confirmed'
    join public.eva_finance_installments n on n.id = pay.installment_id and n.contract_id = v_contract.id
     and n.empresa_id = p_empresa_id
    join private.eva_patient_plan_subscription_periods period on period.installment_id = n.id
     and period.status = 'RECEIVED'
   where ent.empresa_id = p_empresa_id and ent.product_id = p_product_id and ent.client_id = p_client_id
     and ent.entitlement_type = 'PA' and ent.status in ('ACTIVE', 'EXPIRED', 'SUSPENDED')
     and ent.valid_until <= now();
  if v_paid_until is null then return state; end if;

  v_rules := private.eva_billing_nonpayment_rules(p_empresa_id);
  v_days := case when v_rules->>'ruleSet' = 'DONO_20261029' then (v_rules->>'suspendDays')::integer else 3 end;
  v_grace_until := (((v_paid_until at time zone 'America/Sao_Paulo')::date + v_days)::timestamp at time zone 'America/Sao_Paulo');
  if v_grace_until <= now() then return state; end if;

  return state || jsonb_build_object('financialStatus', 'PAGANTE', 'canConsultPaid', true,
    'coverageUntil', v_grace_until, 'paidUntil', v_paid_until, 'graceUntil', v_grace_until,
    'version', encode(extensions.digest(jsonb_build_object('inner', state->>'version', 'graceUntil', v_grace_until)::text, 'sha256'), 'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid)
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
