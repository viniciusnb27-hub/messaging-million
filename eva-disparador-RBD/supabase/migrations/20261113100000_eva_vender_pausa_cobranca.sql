-- Eva Vende V1.1-B: cobrança da venda que o cliente respondeu "não reconheço".
--
-- Investigação (regra do dono: sem reescrever função financeira, sem chamar gateway):
--   * A régua (eva_billing_dunning_plan/claim) não tem pausa por venda ou por contrato. Ela só
--     para quando o contrato sai de 'active' (draft/suspended/cancelled), quando a parcela fecha,
--     no opt-out (crm_contact_suppressions) ou no status CANCELADO/CORTESIA/DEGUSTACAO/DEPENDENTE,
--     que é derivado (eva_client_status_resolve) e não tem ajuste manual.
--   * Mudar o status do contrato tem efeito no financeiro e na LSX (suspended vira SUSPENSO e corta
--     o pronto atendimento); opt-out corta todo contato e dispara o opt-out da frente J; cancelar a
--     cobrança no gateway é efeito externo. Nenhum é uma pausa segura e reversível.
--   * Conclusão: não há pausa sem mexer no financeiro. Esta migration NÃO pausa nada: abre uma
--     revisão de cobrança pendente para o financeiro, no alerta que o financeiro já usa
--     (public.eva_data_quality_issues, OPEN -> RESOLVED/IGNORED; entra na contagem
--     data_quality_open da atenção da Diretoria), e grava o evento no eva_event_ledger.
--     A pausa de fato fica para decisão humana do financeiro (pendência do dono no contrato).
--
-- O que entra (só aditivo):
--   1. Flag eva.vender_auditoria_pausa_cobranca (OFF).
--   2. private.eva_vender_billing_review_on_not_recognized(): gatilho AFTER INSERT novo em
--      public.eva_event_ledger, só para sale_audit.not_recognized. Acha a auditoria da venda
--      (private.eva_sale_audits, mesma empresa do evento), abre uma revisão por venda (proposta) e
--      grava sale_audit.billing_review_requested com billingPaused = false. Uma por venda: se já
--      houve revisão da venda (em qualquer status), não abre outra.
--   Não redefine nenhuma função da J/E3 nem do financeiro. Sem envio, sem provedor, sem gateway.
--
-- SECURITY DEFINER (justificativa): o gatilho lê private.eva_sale_audits e
-- public.eva_finance_contracts/installments e grava no ledger e nos alertas, sem GRANT para os
-- papéis da API; search_path vazio, nomes qualificados e nenhum EXECUTE para papel nenhum.
-- Rollback: forward-fix (flag em false; revisões abertas ficam como trilha).
begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.vender_auditoria_pausa_cobranca',
  false,
  jsonb_build_object(
    'description', 'Eva Vende: venda com "não reconheço" abre revisão de cobrança para o financeiro.',
    'release', 'eva_trem_vender_v11'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Revisão de cobrança pendente ──────────────────────────────────────────────────────
create or replace function private.eva_vender_billing_review_on_not_recognized()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_audit private.eva_sale_audits;
  v_entity_type text;
  v_entity_id uuid;
  v_contracts jsonb;
  v_open_installments integer;
  v_issue uuid;
begin
  begin
    if new.aggregate_id is null
       or not private.eva_chips_flag(new.empresa_id, 'eva.vender_auditoria_pausa_cobranca') then
      return null;
    end if;
    -- A auditoria precisa ser da mesma empresa do evento.
    select * into v_audit from private.eva_sale_audits a
     where a.id = new.aggregate_id and a.empresa_id = new.empresa_id;
    if v_audit.id is null then
      return null;
    end if;
    -- Venda MobiMedical: a proposta. Venda de produto (20261113200000): a fonte do produto, com tipo
    -- próprio. Lido por to_jsonb porque as colunas de produto nascem na migration seguinte.
    v_entity_id := coalesce(v_audit.proposal_id, (to_jsonb(v_audit) ->> 'product_source_id')::uuid);
    v_entity_type := case when v_audit.proposal_id is not null then 'sales.proposal'
      else 'sales.' || coalesce(to_jsonb(v_audit) ->> 'product_kind', 'product') end;
    -- Uma revisão por venda.
    if exists (select 1 from public.eva_data_quality_issues q
        where q.empresa_id = v_audit.empresa_id and q.entity_type = v_entity_type
          and q.entity_id = v_entity_id and q.issue_code = 'sale_audit_not_recognized_billing_review')
       or exists (select 1 from public.eva_event_ledger e
        where e.empresa_id = v_audit.empresa_id and e.aggregate_id = v_audit.id
          and e.event_type = 'sale_audit.billing_review_requested') then
      return null;
    end if;

    select coalesce(jsonb_agg(jsonb_build_object('contractId', c.id, 'status', c.status)
             order by c.created_at, c.id), '[]'::jsonb)
      into v_contracts
      from public.eva_finance_contracts c
     where c.empresa_id = v_audit.empresa_id and c.source_lead_id = v_audit.lead_id
       and c.cancelled_at is null and c.status <> 'cancelled';
    select count(*) into v_open_installments
      from public.eva_finance_installments i
      join public.eva_finance_contracts c on c.id = i.contract_id and c.empresa_id = v_audit.empresa_id
     where i.empresa_id = v_audit.empresa_id and c.source_lead_id = v_audit.lead_id
       and i.status in ('pending', 'overdue');

    insert into public.eva_data_quality_issues (empresa_id, entity_type, entity_id, issue_code, severity, evidence)
    values (v_audit.empresa_id, v_entity_type, v_entity_id,
      'sale_audit_not_recognized_billing_review', 'ERROR',
      jsonb_build_object(
        'label', 'Cliente respondeu "não reconheço": revisar a cobrança desta venda',
        'action', 'Financeiro decide pausar ou cancelar pelo fluxo de sempre; nada foi pausado automaticamente',
        'leadId', v_audit.lead_id, 'proposalId', v_audit.proposal_id, 'confirmationId', v_audit.id,
        'sellerId', v_audit.actor_id, 'contracts', v_contracts,
        'openInstallments', v_open_installments, 'billingPaused', false,
        'sourceEventId', new.id))
    on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing
    returning id into v_issue;

    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload, causation_id)
    values (v_audit.empresa_id, 'sale_audit', v_audit.id, 'sale_audit.billing_review_requested',
      jsonb_build_object('leadId', v_audit.lead_id, 'proposalId', v_audit.proposal_id,
        'issueId', v_issue, 'contracts', v_contracts, 'openInstallments', v_open_installments,
        'billingPaused', false, 'reason', 'no_existing_pause_mechanism'),
      new.id);
  exception when others then
    raise warning 'eva_vender_billing_review: falha na venda do evento %: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;
revoke all on function private.eva_vender_billing_review_on_not_recognized()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_billing_review_not_recognized on public.eva_event_ledger;
create trigger eva_vender_billing_review_not_recognized
  after insert on public.eva_event_ledger
  for each row when (new.event_type = 'sale_audit.not_recognized')
  execute function private.eva_vender_billing_review_on_not_recognized();

commit;
