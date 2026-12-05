-- Decisões do dono sobre a conciliação Asaas (chat de 05/11/2026). Vem depois de 20261107100000.
--
--   1. Chargeback de venda avulsa (eva.asaas_chargeback_avulsa, OFF). O pedido e a disputa suspendem
--      o direito clínico do pagamento, dos dependentes também. Disputa ganha
--      (PAYMENT_AWAITING_CHARGEBACK_REVERSAL) devolve sozinho só o que o chargeback suspendeu, com
--      registro no eva_event_ledger. Disputa perdida não tem evento próprio: o Asaas manda
--      PAYMENT_REFUNDED, que já dá a baixa financeira pela caixa. O pagamento fica confirmed durante
--      a disputa. O evento continua HELD (com outro motivo) para seguir no relatório de divergências.
--      Plano mensal fica como está (eva_patient_plan_subscription_inbox) e pacote de sessões também
--      (20261106160000 tira o crédito no pedido e não devolve sozinho).
--   2. Estorno só integral, sem flag nova. eva_finance_refund_request recusa valor parcial e
--      eva_finance_refund_dispatch_claim nunca envia pedido parcial antigo; o RECONCILE, que só lê
--      o Asaas, continua. Parcial feito no Asaas segue HELD review_event_not_terminal, manual.
--   3. Baixa em dinheiro (eva.asaas_baixa_dinheiro, OFF; depende de EVA_ASAAS_RECONCILIATION_CASH=true
--      no worker). A marcação acontece no painel do Asaas, fora do alcance da EVA: a EVA não tem
--      chamada receiveInCash. Com a flag, o que a conciliação achar em RECEIVED_IN_CASH entra em
--      conferência e não vale nada até a Diretoria (C-Level, private.eva_is_diretoria) confirmar.
--      Nem supervisor nem vendedor confirmam, e a guarda de inadimplência deixa de contar esse
--      dinheiro. Confirmar como pago grava na caixa o mesmo evento RECEIVED do webhook, com a taxa
--      do Asaas em zero, e o processador canônico aplica correlação, valor, parcela, imposto e
--      direito clínico. Sem processador paralelo.
--      LACUNA 'cortesia': existe como plano clínico (eva_clinic_courtesy_set), que recusa cliente
--      com contrato vivo (ALREADY_PENDING_CONTRACT), e toda cobrança em dinheiro tem contrato. O
--      financeiro não tem desfecho cortesia (sem status em pagamento ou recebível). Por isso só
--      'PAID' é aceito aqui; a definição do desfecho cortesia é do dono.
--      Desfeito no Asaas antes da confirmação (PAYMENT_RECEIVED_IN_CASH_UNDONE): a conferência fecha
--      como UNDONE. Desfeito depois fica HELD review_event_not_terminal, manual.
--
-- dono: a Diretoria liga eva.asaas_chargeback_avulsa por empresa depois de conferir que o webhook da conta Yatta envia PAYMENT_AWAITING_CHARGEBACK_REVERSAL.
-- dono: a Diretoria liga eva.asaas_baixa_dinheiro por empresa junto com EVA_ASAAS_RECONCILIATION_CASH=true.
--
-- SECURITY DEFINER (justificativa): a tabela de conferência, a caixa do Asaas e as correlações ficam
-- no schema private, que nenhum papel da API alcança. As duas RPCs públicas só têm EXECUTE para
-- authenticated e conferem dentro: listar = leitura financeira (private.eva_n4_finance_reader),
-- confirmar = Diretoria (private.eva_is_diretoria). O seletor da caixa segue só do service_role.
-- search_path vazio. Os passos internos são SECURITY INVOKER, sem EXECUTE para papel da API.
--
-- Migration só aditiva: flags, uma tabela, funções novas, troca exata de trechos no texto vivo
-- (com conferência de identidade e GRANT) e create or replace do seletor com a mesma assinatura.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.asaas_chargeback_avulsa', false, '{}'::jsonb),
  ('eva.asaas_baixa_dinheiro', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function private.eva_asaas_decisoes_live_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare v_def text := pg_catalog.pg_get_functiondef(p_target); v_acl aclitem[]; v_owner oid;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = p_target;
  if strpos(v_def, p_old) = 0 or strpos(substr(v_def, strpos(v_def, p_old) + length(p_old)), p_old) > 0 then
    raise exception 'asaas_decisoes_live_patch_mismatch: %', p_target;
  end if;
  execute replace(v_def, p_old, p_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = p_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'asaas_decisoes_live_patch_identity_changed: %', p_target;
  end if;
end; $$;

-- ── 1. Chargeback de venda avulsa ────────────────────────────────────────────────────────
-- Roda sob a trava do seletor, na ordem de chegada. Evento de pagamento que a EVA ainda não baixou
-- fica como está e volta a ser lido na rodada seguinte.
create function private.eva_finance_asaas_inbox_chargeback(p_empresa uuid, p_account_ref text, p_limit integer)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; pay public.eva_finance_payments;
  v_count integer; v_suspended integer := 0; v_restored integer := 0; v_skipped integer := 0;
begin
  for i in
    select inbox.* from private.eva_finance_asaas_event_inbox inbox
     where inbox.empresa_id = p_empresa and inbox.account_ref = p_account_ref and inbox.status = 'HELD'
       and inbox.hold_reason = 'review_event_not_terminal'
       and inbox.normalized_event->>'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE',
         'PAYMENT_AWAITING_CHARGEBACK_REVERSAL')
       and exists (select 1 from public.eva_finance_payments p
                    where p.empresa_id = inbox.empresa_id and p.provider = 'asaas'
                      and p.provider_payment_id = inbox.normalized_event->>'paymentId')
     order by inbox.received_at, inbox.id
     for update skip locked limit p_limit
  loop
    select * into strict pay from public.eva_finance_payments
     where empresa_id = i.empresa_id and provider = 'asaas' and provider_payment_id = i.normalized_event->>'paymentId'
     for update;
    -- A baixa financeira já saiu (disputa perdida ou estorno): nada a suspender ou devolver.
    if pay.status <> 'confirmed' then
      update private.eva_finance_asaas_event_inbox set hold_reason = 'chargeback_after_reversal' where id = i.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;
    if i.normalized_event->>'eventType' = 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL' then
      -- Só volta o que o chargeback suspendeu, e nunca em contrato encerrado nesse meio tempo.
      update public.eva_clinic_entitlements ent
         set status = 'ACTIVE', updated_at = now(),
             metadata = (ent.metadata - 'chargebackSuspendedAt' - 'chargebackInboxId')
               || jsonb_build_object('chargebackRestoredAt', now(), 'chargebackRestoredInboxId', i.id)
        from private.eva_clinic_received_entitlements receipt
        join public.eva_finance_installments n on n.id = pay.installment_id
        join public.eva_finance_contracts c on c.id = n.contract_id
       where receipt.entitlement_id = ent.id and receipt.payment_id = pay.id
         and ent.status = 'SUSPENDED' and ent.metadata ? 'chargebackSuspendedAt'
         and c.cancelled_at is null and c.status in ('active', 'completed');
      get diagnostics v_count = row_count;
      v_restored := v_restored + v_count;
      update private.eva_finance_asaas_event_inbox set hold_reason = 'chargeback_access_restored' where id = i.id;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
      values (i.empresa_id, 'finance.asaas_payment', pay.id, 'finance.asaas_payment.chargeback_won', 'SYSTEM_RECONCILIATION',
        jsonb_build_object('inboxId', i.id, 'eventId', i.event_id, 'restoredEntitlements', v_count, 'externalEffects', false));
    else
      update public.eva_clinic_entitlements ent
         set status = 'SUSPENDED', updated_at = now(),
             metadata = ent.metadata || jsonb_build_object('chargebackSuspendedAt', now(), 'chargebackInboxId', i.id)
        from private.eva_clinic_received_entitlements receipt
       where receipt.entitlement_id = ent.id and receipt.payment_id = pay.id and ent.status = 'ACTIVE';
      get diagnostics v_count = row_count;
      v_suspended := v_suspended + v_count;
      update private.eva_finance_asaas_event_inbox set hold_reason = 'chargeback_access_suspended' where id = i.id;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
      values (i.empresa_id, 'finance.asaas_payment', pay.id, 'finance.asaas_payment.chargeback_suspended', 'SYSTEM_RECONCILIATION',
        jsonb_build_object('inboxId', i.id, 'eventId', i.event_id, 'eventType', i.normalized_event->>'eventType',
          'suspendedEntitlements', v_count, 'externalEffects', false));
    end if;
  end loop;
  return jsonb_build_object('suspended', v_suspended, 'restored', v_restored, 'skipped', v_skipped);
end; $$;
revoke all on function private.eva_finance_asaas_inbox_chargeback(uuid, text, integer)
  from public, anon, authenticated, service_role;

-- Igual ao de 20261031230400 com a flag desligada (mesmo recibo); o passo novo roda sob a mesma trava.
create or replace function public.eva_finance_asaas_payment_inbox_process_scoped(
 p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 25
) returns jsonb language plpgsql security definer set search_path='' as $$
declare previous_scope text:=current_setting('eva.asaas_inbox_scope',true); result jsonb;
 v_orphan boolean; v_info boolean; v_dono boolean; v_card boolean; v_chargeback boolean; v_locked boolean:=false;
 v_orphans jsonb; v_ignored integer; v_lifted integer;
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
 v_dono:=private.eva_chips_flag(p_empresa_id,'eva.cobranca_regras_dono')
   and private.eva_chips_flag(p_empresa_id,'eva.cobranca_cancelamento_automatico');
 if v_orphan or v_info or v_dono or v_card or v_chargeback then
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
 if v_locked and v_info then
  v_ignored:=private.eva_finance_asaas_inbox_informational(p_empresa_id,p_account_ref,200);
  result:=result||jsonb_build_object('informational',v_ignored,
   'stuckAlerts',private.eva_finance_asaas_inbox_stuck_alerts(p_empresa_id,p_product_id,p_account_ref));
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

-- ── 2. Estorno só integral ───────────────────────────────────────────────────────────────
select private.eva_asaas_decisoes_live_patch('public.eva_finance_refund_request(uuid,uuid,bigint,text)'::regprocedure,
$o$    raise exception 'finance_refund_amount_invalid' using errcode='22023';
  end if;$o$,
$n$    raise exception 'finance_refund_amount_invalid' using errcode='22023';
  end if;
  -- 20261107110000 (dono, 05/11): só estorno integral; parcial segue retido e manual.
  if v_done <> 0 or p_amount_cents <> p.amount_cents then
    raise exception 'finance_refund_partial_disabled' using errcode='22023';
  end if;$n$);

select private.eva_asaas_decisoes_live_patch('public.eva_finance_refund_dispatch_claim(uuid)'::regprocedure,
$o$  if r.status = 'APPROVED' then v_mode := 'DISPATCH';$o$,
$n$  -- 20261107110000: pedido parcial antigo nunca sai; o RECONCILE só lê o Asaas.
  if r.status = 'APPROVED' and not r.full_refund then
    raise exception 'finance_refund_partial_disabled' using errcode='22023';
  end if;
  if r.status = 'APPROVED' then v_mode := 'DISPATCH';$n$);

-- ── 3. Baixa em dinheiro em conferência ──────────────────────────────────────────────────
create table private.eva_finance_asaas_cash_reviews (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check (length(account_ref) between 1 and 255),
  provider_payment_id text not null check (length(provider_payment_id) between 1 and 255),
  gross_amount_cents bigint not null check (gross_amount_cents > 0),
  -- O evento normalizado da conciliação, base do evento RECEIVED da confirmação.
  provider_event jsonb not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'CONFIRMED_PAID', 'UNDONE')),
  detected_at timestamptz not null default now(),
  confirmed_by uuid references auth.users(id) on delete restrict,
  confirmed_at timestamptz,
  confirmation_note text check (confirmation_note is null or char_length(btrim(confirmation_note)) between 5 and 500),
  inbox_id uuid references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  updated_at timestamptz not null default now(),
  unique (empresa_id, account_ref, provider_payment_id),
  check ((status = 'CONFIRMED_PAID') = (confirmed_by is not null))
);
create index eva_finance_asaas_cash_reviews_empresa_idx
  on private.eva_finance_asaas_cash_reviews(empresa_id, detected_at desc);
alter table private.eva_finance_asaas_cash_reviews enable row level security;
revoke all on private.eva_finance_asaas_cash_reviews from public, anon, authenticated, service_role;
create policy eva_finance_asaas_cash_reviews_finance_read on private.eva_finance_asaas_cash_reviews
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));

-- Chamada pela conciliação, que já validou o evento. Flag desligada: nada muda.
create function private.eva_finance_cash_review_register(p_empresa uuid, p_account_ref text, p_event jsonb)
returns void language plpgsql security invoker set search_path='' as $$
declare v_id uuid;
begin
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_baixa_dinheiro') then return; end if;
  if (p_event->>'grossAmountCents')::bigint <= 0 then return; end if;
  insert into private.eva_finance_asaas_cash_reviews(empresa_id, account_ref, provider_payment_id, gross_amount_cents, provider_event)
  values (p_empresa, p_account_ref, p_event->>'paymentId', (p_event->>'grossAmountCents')::bigint, p_event)
  on conflict (empresa_id, account_ref, provider_payment_id) do update set
    status = 'PENDING', gross_amount_cents = excluded.gross_amount_cents, provider_event = excluded.provider_event,
    detected_at = now(), updated_at = now()
    where private.eva_finance_asaas_cash_reviews.status = 'UNDONE'
  returning id into v_id;
  if v_id is not null then
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (p_empresa, 'finance.asaas_cash_review', v_id, 'finance.cash_receipt.detected', 'SYSTEM_RECONCILIATION',
      jsonb_build_object('paymentId', p_event->>'paymentId', 'amountCents', (p_event->>'grossAmountCents')::bigint,
        'externalEffects', false));
  end if;
end; $$;
revoke all on function private.eva_finance_cash_review_register(uuid, text, jsonb)
  from public, anon, authenticated, service_role;

select private.eva_asaas_decisoes_live_patch('public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer)'::regprocedure,
$o$        v_cash_seen := v_cash_seen + 1;
        continue;$o$,
$n$        v_cash_seen := v_cash_seen + 1;
        -- 20261107110000: com eva.asaas_baixa_dinheiro, entra em conferência da Diretoria.
        perform private.eva_finance_cash_review_register(r.empresa_id, r.account_ref, e);
        continue;$n$);

-- Dinheiro sem confirmação da Diretoria não segura suspensão por inadimplência.
select private.eva_asaas_decisoes_live_patch('private.eva_billing_nonpayment_payment_signal(uuid,uuid,uuid,uuid)'::regprocedure,
$o$and pv.provider_status in ('RECEIVED','CONFIRMED','RECEIVED_IN_CASH')$o$,
$n$and (pv.provider_status in ('RECEIVED','CONFIRMED')
                  or (pv.provider_status = 'RECEIVED_IN_CASH'
                      and not private.eva_chips_flag(p_empresa, 'eva.asaas_baixa_dinheiro')))$n$);

create function public.eva_finance_cash_receipt_list(p_empresa_id uuid, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_n4_finance_reader(p_empresa_id) then
    raise exception 'finance_cash_access_denied' using errcode='42501';
  end if;
  return jsonb_build_object(
    'enabled', coalesce(private.eva_chips_flag(p_empresa_id, 'eva.asaas_baixa_dinheiro'), false),
    'canConfirm', coalesce(private.eva_is_diretoria(p_empresa_id, auth.uid()), false),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', q.id, 'paymentId', q.provider_payment_id, 'amountCents', q.gross_amount_cents,
        'paymentDate', q.provider_event->>'paymentDate', 'status', q.status, 'detectedAt', q.detected_at,
        'confirmedAt', q.confirmed_at, 'contractNumber', k.contract_number,
        'inboxStatus', ib.status, 'holdReason', ib.hold_reason)
        order by (q.status = 'PENDING') desc, q.detected_at desc)
      from (select * from private.eva_finance_asaas_cash_reviews x where x.empresa_id = p_empresa_id
             order by (x.status = 'PENDING') desc, x.detected_at desc
             limit greatest(1, least(coalesce(p_limit, 50), 200))) q
      left join private.eva_finance_asaas_event_inbox ib on ib.id = q.inbox_id
      left join lateral (
        select c.contract_number from public.eva_finance_contracts c
         where c.id = coalesce(
           (select cr.source_contract_id from private.eva_finance_asaas_payment_correlations cr
             where cr.empresa_id = q.empresa_id and cr.account_ref = q.account_ref
               and cr.provider_payment_id = q.provider_payment_id),
           (select g.contract_id from private.eva_finance_contract_provider_charges g
             where g.empresa_id = q.empresa_id and g.account_ref = q.account_ref
               and g.provider_payment_id = q.provider_payment_id))
      ) k on true), '[]'::jsonb),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_cash_receipt_list(uuid, integer) from public, anon, service_role;
grant execute on function public.eva_finance_cash_receipt_list(uuid, integer) to authenticated;

-- Só a Diretoria. 'PAID' é o único desfecho (lacuna da cortesia no cabeçalho).
create function public.eva_finance_cash_receipt_confirm(p_review_id uuid, p_outcome text, p_note text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_finance_asaas_cash_reviews; v_event jsonb; v_inbox uuid;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  select * into r from private.eva_finance_asaas_cash_reviews where id = p_review_id for update;
  if r.id is null or not coalesce(private.eva_is_diretoria(r.empresa_id, auth.uid()), false) then
    raise exception 'finance_cash_access_denied' using errcode='42501';
  end if;
  if not coalesce(private.eva_chips_flag(r.empresa_id, 'eva.asaas_baixa_dinheiro'), false) then
    raise exception 'finance_cash_disabled' using errcode='55000';
  end if;
  if p_outcome is distinct from 'PAID' then
    raise exception 'finance_cash_outcome_invalid' using errcode='22023';
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 5 and 500 then
    raise exception 'finance_cash_note_required' using errcode='22023';
  end if;
  if r.status <> 'PENDING' then
    raise exception 'finance_cash_not_pending' using errcode='22023';
  end if;
  -- Desfeito no Asaas depois de detectado: não há o que confirmar.
  if exists (select 1 from private.eva_finance_asaas_event_inbox u
              where u.empresa_id = r.empresa_id and u.account_ref = r.account_ref
                and u.normalized_event->>'paymentId' = r.provider_payment_id
                and u.normalized_event->>'eventType' = 'PAYMENT_RECEIVED_IN_CASH_UNDONE'
                and u.received_at > r.detected_at) then
    update private.eva_finance_asaas_cash_reviews set status = 'UNDONE', updated_at = now() where id = r.id;
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
    values (r.empresa_id, 'finance.asaas_cash_review', r.id, 'finance.cash_receipt.undone', 'FINANCE_CONTROL',
      jsonb_build_object('paymentId', r.provider_payment_id, 'externalEffects', false), auth.uid());
    return jsonb_build_object('id', r.id, 'status', 'UNDONE', 'externalEffects', false);
  end if;
  -- Sem cobrança da EVA por trás, o evento só ficaria retido na caixa.
  if not exists (select 1 from private.eva_finance_asaas_payment_correlations c
                  where c.empresa_id = r.empresa_id and c.account_ref = r.account_ref
                    and c.provider_payment_id = r.provider_payment_id)
     and not exists (select 1 from private.eva_finance_contract_provider_charges g
                      where g.empresa_id = r.empresa_id and g.account_ref = r.account_ref
                        and g.provider_payment_id = r.provider_payment_id) then
    raise exception 'finance_cash_uncorrelated' using errcode='22023';
  end if;
  -- Mesmo contrato da caixa: o processador canônico decide parcela, imposto e direito clínico.
  v_event := r.provider_event || jsonb_build_object(
    'eventId', 'eva_cash_confirmed_' || r.provider_payment_id,
    'eventType', 'PAYMENT_RECEIVED', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED',
    'netAmountCents', coalesce(nullif(r.provider_event->'netAmountCents', 'null'::jsonb), r.provider_event->'grossAmountCents'));
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
  values (r.empresa_id, r.account_ref, v_event->>'eventId', v_event)
  on conflict (account_ref, event_id) do nothing
  returning id into v_inbox;
  if v_inbox is null then
    select id into strict v_inbox from private.eva_finance_asaas_event_inbox
     where account_ref = r.account_ref and event_id = v_event->>'eventId' and empresa_id = r.empresa_id;
  end if;
  update private.eva_finance_asaas_cash_reviews
     set status = 'CONFIRMED_PAID', confirmed_by = auth.uid(), confirmed_at = now(),
         confirmation_note = btrim(p_note), inbox_id = v_inbox, updated_at = now()
   where id = r.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (r.empresa_id, 'finance.asaas_cash_review', r.id, 'finance.cash_receipt.confirmed', 'FINANCE_CONTROL',
    jsonb_build_object('paymentId', r.provider_payment_id, 'amountCents', r.gross_amount_cents, 'outcome', 'PAID',
      'inboxId', v_inbox, 'note', btrim(p_note), 'externalEffects', false), auth.uid());
  return jsonb_build_object('id', r.id, 'status', 'CONFIRMED_PAID', 'inboxId', v_inbox, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_cash_receipt_confirm(uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_finance_cash_receipt_confirm(uuid, text, text) to authenticated;

drop function private.eva_asaas_decisoes_live_patch(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
