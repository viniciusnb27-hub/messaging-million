-- Financeiro, rodada final (25/10): correções de valor, cobrança indevida e fila presa.
--
-- 1. Contrato em rascunho não é atraso. eva_patient_plan_prepare cria o contrato 'draft' com a
--    parcela 1 vencendo hoje. Quem só clicou em "contratar" e não pagou virava ATRASADO no dia
--    seguinte (a camada da cortesia, da degustação e do pós-pago devolve ATRASADO antes da
--    própria regra), INADIMPLENTE no status e, com a carência de 20261026490000, SUSPENSO no 11º
--    dia, com a LSX inativada. Atingia CORTESIA, DEGUSTACAO, vida pós-paga e lead sem plano.
--    Agora parcela vencida e período OVERDUE só contam para contrato que já saiu do rascunho
--    (o 1º pagamento ativa o contrato). Pagamento confirmado continua contando.
-- 2. A data base da carência (vencimento mais antigo em aberto) ignorava só a parcela do upgrade.
--    Agora ignora também o PIX anual e as parcelas mensais cobertas pelo bloco anual pago, como
--    o estado financeiro (20261024270600). Antes, o 1º atraso depois do ano pago virava SUSPENSO
--    no mesmo dia, sem os 10 dias de carência.
-- 3. Dois upgrades seguidos sem sincronizar com o Asaas: o recebimento no mensal antigo do 1º
--    upgrade passava pela retenção, mas o ajuste da parcela exigia to_monthly_cents do 1º >= mensal
--    atual (falso no 2º upgrade). O pagamento ficava retido e o titular, pagando, virava
--    INADIMPLENTE. Agora basta a parcela estar acima do valor recebido.
-- 4. Régua de cobrança (flag eva.billing_dunning, desligada): não cobra o PIX avulso do upgrade
--    nem do anual (não é mensalidade) e não cobra parcela mensal coberta pelo ano pago. A data de
--    suspensão das mensagens passa a ser a da carência (vencimento mais antigo + carência + 1),
--    a mesma do status; antes prometia o fim da cobertura (~30 dias) quando o cliente já estava
--    SUSPENSO no 11º dia.
-- 5. NFS-e (flag eva.nfse_emission, desligada):
--    * a varredura filtra antes do LIMIT: 50 pagamentos que não geram nota não travam mais a fila;
--    * nota para todo pagamento confirmado de quem paga (PAGANTE, INADIMPLENTE, SUSPENSO,
--      CANCELADO): quem pagou outubro e atrasou novembro recebe a nota de outubro. Continua sem
--      nota CORTESIA, DEGUSTACAO, DEPENDENTE, valor zero e pagamento estornado;
--    * claim de EMITIR sem resultado gravado (o worker caiu ou o relatório falhou) volta como
--      CONSULTAR: nunca emite duas vezes a mesma nota;
--    * "Reemitir" sempre consulta antes;
--    * nota emitida depois de o pagamento ser estornado vai para cancelamento; a varredura não
--      cancela direto uma nota que está em voo; nota em ERRO com estorno volta à fila para
--      consultar e cancelar.
-- 6. DRE: data do lançamento e do estorno em São Paulo (estorno às 22h do último dia caía no mês
--    seguinte).
-- 7. Cobrança avulsa do contrato (multa, fatura pós-paga) que ficou PENDING de um dia para o
--    outro: o vencimento passa para hoje antes de enviar (o Asaas recusa data passada e a tarefa
--    acabava em REVIEW sem cobrar).
-- Sem chamada ao Asaas, segredo, flag ou cobrança nova. Remendos do texto vivo com ocorrência
-- única; dono, ACL, SECURITY DEFINER, volatilidade e search_path ficam iguais.
begin;

create function private.eva_financeiro_rf_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'financeiro_rodada_final_patch_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'financeiro_rodada_final_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_financeiro_rf_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- ── 1. Rascunho não é atraso ────────────────────────────────────────────────────────────────
select private.eva_financeiro_rf_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$  elsif period.status='OVERDUE' or c.status='suspended' then state:='ATRASADO'; coverage:=null;$old$,
 $new$  elsif (period.status='OVERDUE' and c.status<>'draft') or c.status='suspended' then state:='ATRASADO'; coverage:=null;$new$);
select private.eva_financeiro_rf_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$  elsif exists(select 1 from public.eva_finance_installments n where n.contract_id=c.id$old$,
 $new$  elsif c.status<>'draft' and exists(select 1 from public.eva_finance_installments n where n.contract_id=c.id$new$);

-- ── 2. Base da carência sem o PIX anual nem as parcelas cobertas pelo ano pago ─────────────
select private.eva_financeiro_rf_patch('public.eva_client_status_resolve(uuid,uuid)',
 $old$        and i.legacy_source is distinct from 'eva_patient_plan_upgrade';$old$,
 $new$        and i.legacy_source is distinct from 'eva_patient_plan_upgrade'
        and i.legacy_source is distinct from 'eva_patient_plan_annual'
        and not private.eva_patient_plan_annual_covers(v_contract.id,i.due_date);$new$);

-- ── 3. Valor antigo aceito também depois de dois upgrades sem sincronizar ──────────────────
select private.eva_financeiro_rf_patch('private.eva_patient_plan_upgrade_accept_old_value(uuid,uuid,uuid)',
 $old$      and x.from_monthly_cents=v_gross and x.to_monthly_cents>=n.amount_cents$old$,
 $new$      and x.from_monthly_cents=v_gross and n.amount_cents>v_gross$new$);

-- ── 4. Régua de cobrança ────────────────────────────────────────────────────────────────────
-- Primeiro dia sem acesso da parcela do plano do paciente: vencimento mais antigo em aberto do
-- contrato (o desta parcela, se for o mais antigo) + carência + 1, a mesma conta de
-- eva_client_status_resolve. Sem período do plano (pós-pago, outras cobranças): vencimento +
-- suspend_after_days, como antes.
-- SECURITY DEFINER (justificativa): lê o schema private (períodos do plano, carência) como a
-- versão anterior; sem EXECUTE para nenhum papel da API (só a régua DEFINER a chama).
create or replace function private.eva_billing_suspension_date(p_installment_id uuid, p_due date, p_settings private.eva_billing_dunning_settings)
returns date language sql stable security definer set search_path='' as $$
  select case
    when exists(select 1 from private.eva_patient_plan_subscription_periods p where p.installment_id=p_installment_id) then
      (select least(p_due,coalesce(min(o.due_date),p_due))+private.eva_client_status_grace_days(i.empresa_id)+1
         from public.eva_finance_installments i
         left join public.eva_finance_installments o on o.contract_id=i.contract_id and o.empresa_id=i.empresa_id
          and o.status in ('pending','overdue','partial')
          and o.legacy_source is distinct from 'eva_patient_plan_upgrade'
          and o.legacy_source is distinct from 'eva_patient_plan_annual'
          and not private.eva_patient_plan_annual_covers(o.contract_id,o.due_date)
        where i.id=p_installment_id
        group by i.empresa_id)
    else p_due + p_settings.suspend_after_days end;
$$;
revoke all on function private.eva_billing_suspension_date(uuid, date, private.eva_billing_dunning_settings)
  from public, anon, authenticated, service_role;

select private.eva_financeiro_rf_patch('public.eva_billing_dunning_plan(uuid,timestamp with time zone)',
 $old$       and i.due_date between v_today - 70 and v_today + 3$old$,
 $new$       and i.due_date between v_today - 70 and v_today + 3
       -- 20261026650000: o PIX avulso do upgrade e do anual não é mensalidade, e o ano pago cobre.
       and i.legacy_source is distinct from 'eva_patient_plan_upgrade'
       and i.legacy_source is distinct from 'eva_patient_plan_annual'
       and not private.eva_patient_plan_annual_covers(c.id,i.due_date)$new$);

-- Passo já planejado de parcela que o ano pago passou a cobrir: cancela antes de enviar.
select private.eva_financeiro_rf_patch('public.eva_billing_dunning_claim(uuid,integer,timestamp with time zone)',
 $old$    if m.installment_status not in ('pending','overdue') or m.contract_status <> 'active' or m.cancelled_at is not null then$old$,
 $new$    if m.installment_status not in ('pending','overdue') or m.contract_status <> 'active' or m.cancelled_at is not null
       or private.eva_patient_plan_annual_covers(m.contract_id,m.due_date) then$new$);

-- ── 5. NFS-e ────────────────────────────────────────────────────────────────────────────────
-- Status que nunca geram nota: não há cobrança para eles (regra do dono).
create function private.eva_nfse_payer_eligible(p_empresa uuid, p_lead uuid)
returns boolean language sql stable set search_path='' as $$
  select p_lead is not null
     and coalesce(public.eva_client_status_resolve(p_empresa, p_lead) ->> 'status', '')
         not in ('CORTESIA', 'DEGUSTACAO', 'DEPENDENTE');
$$;
revoke all on function private.eva_nfse_payer_eligible(uuid, uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê pagamentos, contratos e o status do cliente de todas as
-- empresas e grava a fila, como a versão anterior; só service_role executa e o corpo recusa
-- qualquer outro papel.
create or replace function public.eva_nfse_sweep(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s record;
  r record;
  v_doc text;
  v_enqueued integer := 0;
  v_cancel_requested integer := 0;
  v_cancelled_direct integer := 0;
  v_rows integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'nfse_sweep_invalid_limit' using errcode = '22023';
  end if;

  for s in
    select * from public.eva_nfse_settings
     where emit_from is not null
       and private.eva_nfse_settings_ready(empresa_id)
       and private.eva_patient_plan_flag(empresa_id, 'eva.nfse_emission')
  loop
    -- Pagamentos confirmados do Asaas, ainda sem nota, de quem paga e valor maior que zero.
    -- O filtro do cliente vem antes do LIMIT: um pagamento que não gera nota não ocupa a vez.
    for r in
      select p.id as payment_id, p.empresa_id, p.amount_cents, p.paid_at,
             c.id as contract_id, coalesce(c.source_lead_id, cu.source_lead_id) as lead_id,
             cu.legal_name, cu.document
        from public.eva_finance_payments p
        join public.eva_finance_installments i on i.id = p.installment_id
        join public.eva_finance_contracts c on c.id = i.contract_id
        join public.eva_finance_customers cu on cu.id = c.customer_id
       where p.empresa_id = s.empresa_id
         and p.provider = 'asaas'
         and p.status = 'confirmed'
         and p.amount_cents > 0
         and p.paid_at >= greatest(
               (s.emit_from::timestamp at time zone 'America/Sao_Paulo'),
               pg_catalog.now() - interval '45 days')
         and not exists (select 1 from public.eva_nfse_invoices n where n.payment_id = p.id)
         and private.eva_nfse_payer_eligible(p.empresa_id, coalesce(c.source_lead_id, cu.source_lead_id))
       order by p.paid_at
       limit p_limit
    loop
      v_doc := regexp_replace(coalesce(r.document, ''), '[^0-9]', '', 'g');
      insert into public.eva_nfse_invoices(
        empresa_id, payment_id, contract_id, client_id, serie_rps, ambiente, amount_cents,
        competence_date, tomador_name, tomador_doc_masked)
      values (
        r.empresa_id, r.payment_id, r.contract_id, r.lead_id, s.serie_rps, s.ambiente, r.amount_cents,
        (r.paid_at at time zone 'America/Sao_Paulo')::date, left(r.legal_name, 200),
        private.eva_nfse_mask_document(v_doc))
      on conflict (payment_id) do nothing;
      get diagnostics v_rows = row_count;
      v_enqueued := v_enqueued + v_rows;
    end loop;
  end loop;

  -- Estorno ou cancelamento do pagamento: nota nunca emitida (e fora de voo) vira CANCELADA;
  -- nota emitida (ou com resposta ainda desconhecida) ganha pedido de cancelamento.
  update public.eva_nfse_invoices n
     set status = 'CANCELADA', phase = 'CONCLUIDA', cancelled_at = pg_catalog.now(),
         reason_code = 'pagamento_estornado',
         reason_message = 'Pagamento estornado ou cancelado antes da emissão da nota.',
         updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.status in ('PENDENTE', 'ERRO')
     and n.phase = 'EMITIR'
     -- Reservada e sem resultado gravado, a nota pode existir no provedor: em voo, o resultado
     -- decide; claim antigo vai para consulta no passo abaixo. Só cancela direto o que nunca saiu.
     and n.claimed_at is null;
  get diagnostics v_cancelled_direct = row_count;

  update public.eva_nfse_invoices n
     set cancel_requested_at = pg_catalog.now(),
         phase = case when n.status = 'EMITIDA' then 'CANCELAR'
                      when n.phase = 'EMITIR' then 'CONSULTAR' else n.phase end,
         -- ERRO volta para a fila: a consulta acha a nota (cancela) ou não (encerra).
         status = case when n.status = 'ERRO' then 'PENDENTE' else n.status end,
         next_attempt_at = pg_catalog.now(), attempts = 0, updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.cancel_requested_at is null
     and (n.status = 'EMITIDA' or (n.status = 'PENDENTE' and n.phase = 'CONSULTAR')
          or (n.status = 'ERRO' and n.phase in ('CONSULTAR', 'CANCELAR'))
          or (n.status = 'PENDENTE' and n.phase = 'EMITIR' and n.claimed_at is not null
              and n.claimed_at < pg_catalog.now() - interval '10 minutes'));
  get diagnostics v_cancel_requested = row_count;

  return jsonb_build_object('enqueued', v_enqueued, 'cancelRequested', v_cancel_requested,
    'cancelledDirect', v_cancelled_direct);
end; $$;
revoke all on function public.eva_nfse_sweep(integer) from public, anon, authenticated;
grant execute on function public.eva_nfse_sweep(integer) to service_role;

-- Claim: EMITIR que já foi reservado e não teve resultado gravado (worker caiu, relatório
-- falhou) vira CONSULTAR. A consulta acha a nota (ISSUED) ou devolve NOT_FOUND, que volta
-- para EMITIR. Nunca duas notas para o mesmo pagamento.
select private.eva_financeiro_rf_patch('public.eva_nfse_claim(integer)',
 $old$  loop
    select * into s from public.eva_nfse_settings where empresa_id = n.empresa_id;$old$,
 $new$  loop
    if n.phase = 'EMITIR' and n.claimed_at is not null then
      update public.eva_nfse_invoices set phase = 'CONSULTAR' where id = n.id;
      n.phase := 'CONSULTAR';
    end if;
    select * into s from public.eva_nfse_settings where empresa_id = n.empresa_id;$new$);

-- Resultado ISSUED de uma nota cujo pagamento foi estornado enquanto ela estava em voo: a
-- nota existe e precisa ser cancelada.
select private.eva_financeiro_rf_patch('public.eva_nfse_report(uuid,text,jsonb)',
 $old$  if p_outcome = 'ISSUED' then$old$,
 $new$  if p_outcome = 'ISSUED' and n.cancel_requested_at is null and (n.status = 'CANCELADA' or exists(
       select 1 from public.eva_finance_payments p where p.id = n.payment_id
          and p.status in ('refunded', 'chargeback', 'cancelled'))) then
    update public.eva_nfse_invoices set cancel_requested_at = pg_catalog.now(), cancelled_at = null,
        reason_code = null, reason_message = null
      where id = n.id;
    n.cancel_requested_at := pg_catalog.now();
  end if;
  if p_outcome = 'ISSUED' then$new$);

-- Reemitir sempre consulta antes: a nota pode já existir no provedor.
select private.eva_financeiro_rf_patch('public.eva_nfse_retry(uuid,uuid)',
 $old$      phase = case when phase = 'CONSULTAR' then 'CONSULTAR' else 'EMITIR' end,$old$,
 $new$      phase = 'CONSULTAR',$new$);

-- ── 6. DRE em São Paulo ─────────────────────────────────────────────────────────────────────
select private.eva_financeiro_rf_patch('private.eva_finance_post_receivable(uuid)',
 $old$    v_date:=coalesce(v_r.available_at::date,v_r.created_at::date,(pg_catalog.now() at time zone 'America/Sao_Paulo')::date);$old$,
 $new$    v_date:=coalesce((v_r.available_at at time zone 'America/Sao_Paulo')::date,(v_r.created_at at time zone 'America/Sao_Paulo')::date,(pg_catalog.now() at time zone 'America/Sao_Paulo')::date);$new$);
select private.eva_financeiro_rf_patch('private.eva_finance_post_receivable(uuid)',
 $old$    v_date:=v_r.reversed_at::date;$old$,
 $new$    v_date:=(v_r.reversed_at at time zone 'America/Sao_Paulo')::date;$new$);

-- ── 7. Cobrança avulsa do contrato não sai com vencimento passado ──────────────────────────
select private.eva_financeiro_rf_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)',
 $old$    v_lease:=gen_random_uuid();
    update private.eva_finance_contract_provider_charges set status='DISPATCHING'$old$,
 $new$    if v_mode='DISPATCH' and g.due_date<v_today then
      update private.eva_finance_contract_provider_charges set due_date=v_today where id=g.id;
      g.due_date:=v_today;
    end if;
    v_lease:=gen_random_uuid();
    update private.eva_finance_contract_provider_charges set status='DISPATCHING'$new$);

drop function private.eva_financeiro_rf_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
