-- Trem 47, frente F1 (29/10, dono): cartão confirmado ativa o plano, PIX do plano vence no mínimo
-- em D+1, e o seletor da caixa do Asaas com os passos novos (20261031230200/230300).
--
--   1. Cartão (pedido da F10): com a flag NOVA eva.asaas_cartao_confirmado ligada na empresa, o
--      PAYMENT_CONFIRMED (cartão: pagamento aprovado, saldo ainda não liberado) é baixado pelo
--      processador canônico com as MESMAS regras do PAYMENT_RECEIVED (correlação, valor, parcela,
--      contrato, imposto e taxa, direito clínico). O PAYMENT_RECEIVED que chega depois para a mesma
--      cobrança vira IGNORED (informational:received_after_confirmed), nunca uma segunda baixa.
--      Flag desligada: o CONFIRMED continua HELD (event_not_payment_received), como hoje.
--      O PIX nunca manda CONFIRMED (vai direto a RECEIVED): nada muda para a MobiMedical.
--      Estorno/chargeback, a trava de uma baixa por cobrança e a guarda de período encerrado ou
--      assinatura cancelada passam a aceitar a baixa feita pelo CONFIRMED.
--   2. PIX do plano vence no mínimo em D+1 (dono, 29/10; causa do S6: vencimento no próprio dia fez o
--      Asaas gerar a 1ª cobrança na hora e o paciente ter ~43 min). Atrás de eva.cobranca_regras_dono:
--      o plano novo (eva_patient_plan_prepare) e a renovação do rascunho parado
--      (eva_patient_plan_refresh_draft_due_date) vencem amanhã. Sem a flag, vencem hoje, como antes.
--      Também os PIX avulsos (upgrade, anual, consulta paga), na parcela e na cobrança, e a cobrança
--      parada reenviada pela fila (eva_finance_contract_provider_claim). "Sem exceção" (dono).
--   3. Seletor da caixa do Asaas (eva_finance_asaas_payment_inbox_process_scoped), mesma assinatura e
--      GRANT: antes do processador, a assinatura órfã (eva.asaas_assinatura_orfa); depois, os eventos
--      informativos e o alerta de cobrança travada (eva.asaas_eventos_informativos), o RECEIVED depois
--      do cartão confirmado (eva.asaas_cartao_confirmado) e a suspensão paga liberada na hora
--      (eva.cobranca_regras_dono + eva.cobranca_cancelamento_automatico). Flags desligadas: mesmo
--      recibo de antes, byte a byte.
--
-- SECURITY DEFINER (justificativa): funções private que leem a caixa do Asaas e flags, sem EXECUTE
-- para nenhum papel da API; o seletor segue só do service_role. search_path vazio. Migration só
-- aditiva: troca exata de trechos no texto vivo (com conferência de identidade e GRANT), funções
-- novas e create or replace com a mesma assinatura.
begin;

-- dono: a Diretoria liga eva.asaas_cartao_confirmado por empresa quando o checkout por cartão (F10) for ao ar.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.asaas_cartao_confirmado', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Cartão confirmado ─────────────────────────────────────────────────────────────────
create function private.eva_finance_asaas_card_confirmed(p_inbox private.eva_finance_asaas_event_inbox)
returns boolean language sql stable security definer set search_path='' as $$
  select p_inbox.normalized_event->>'eventType' = 'PAYMENT_CONFIRMED'
     and p_inbox.normalized_event->>'paymentStatus' = 'CONFIRMED'
     and p_inbox.normalized_event->>'category' = 'CONFIRMED'
     and private.eva_chips_flag(p_inbox.empresa_id, 'eva.asaas_cartao_confirmado');
$$;
revoke all on function private.eva_finance_asaas_card_confirmed(private.eva_finance_asaas_event_inbox)
  from public, anon, authenticated, service_role;

create function private.eva_finance_live_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare v_def text := pg_catalog.pg_get_functiondef(p_target); v_acl aclitem[]; v_owner oid;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = p_target;
  if strpos(v_def, p_old) = 0 or strpos(substr(v_def, strpos(v_def, p_old) + length(p_old)), p_old) > 0 then
    raise exception 'f47_live_patch_mismatch: %', p_target;
  end if;
  execute replace(v_def, p_old, p_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = p_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'f47_live_patch_identity_changed: %', p_target;
  end if;
end; $$;

select private.eva_finance_live_patch('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure,
$o$    if i.normalized_event->>'eventType' is distinct from 'PAYMENT_RECEIVED'
       or i.normalized_event->>'paymentStatus' is distinct from 'RECEIVED'
       or i.normalized_event->>'category' is distinct from 'RECEIVED' then$o$,
$n$    if (i.normalized_event->>'eventType' is distinct from 'PAYMENT_RECEIVED'
       or i.normalized_event->>'paymentStatus' is distinct from 'RECEIVED'
       or i.normalized_event->>'category' is distinct from 'RECEIVED')
       -- 20261031230400: cartão confirmado baixa pelas mesmas regras, só com eva.asaas_cartao_confirmado.
       and not private.eva_finance_asaas_card_confirmed(i) then$n$);

-- O período mensal pago também vale quando a baixa veio do cartão confirmado (só PROCESSED conta).
select private.eva_finance_live_patch('private.eva_patient_plan_subscription_project_receipts(uuid[])'::regprocedure,
$o$i.normalized_event->>'category'='RECEIVED'$o$,
$n$i.normalized_event->>'category' in ('RECEIVED','CONFIRMED')$n$);

-- Estorno/chargeback do cartão: a baixa canônica pode ter vindo do CONFIRMED (só existe com a flag).
select private.eva_finance_live_patch('private.eva_finance_reverse_asaas_payment_from_inbox(uuid)'::regprocedure,
$o$received.normalized_event->>'eventType'='PAYMENT_RECEIVED' and received.normalized_event->>'category'='RECEIVED' and received.status='PROCESSED'$o$,
$n$((received.normalized_event->>'eventType'='PAYMENT_RECEIVED' and received.normalized_event->>'category'='RECEIVED')
    or (received.normalized_event->>'eventType'='PAYMENT_CONFIRMED' and received.normalized_event->>'category'='CONFIRMED'))
    and received.status='PROCESSED'$n$);

-- Uma baixa só por cobrança, venha do RECEIVED ou do CONFIRMED (o índice antigo só olha RECEIVED).
create unique index if not exists eva_finance_asaas_processed_receipt_any_uq
  on private.eva_finance_asaas_event_inbox(empresa_id, (normalized_event->>'paymentId'))
  where status = 'PROCESSED' and normalized_event->>'eventType' in ('PAYMENT_RECEIVED', 'PAYMENT_CONFIRMED');

-- Período encerrado (cancelado, estornado) e assinatura cancelada: o CONFIRMED é tratado como o RECEIVED.
select private.eva_finance_live_patch('private.eva_patient_plan_subscription_inbox(uuid)'::regprocedure,
$o$if p.status in ('CANCELLED','REFUNDED','CHARGEBACK') and i.normalized_event->>'category'='RECEIVED' then$o$,
$n$if p.status in ('CANCELLED','REFUNDED','CHARGEBACK') and i.normalized_event->>'category' in ('RECEIVED','CONFIRMED') then$n$);
select private.eva_finance_live_patch('private.eva_patient_plan_subscription_inbox_after_cancel(uuid,uuid)'::regprocedure,
$o$if i.normalized_event->>'category'='RECEIVED' then$o$,
$n$if i.normalized_event->>'category' in ('RECEIVED','CONFIRMED') then$n$);

-- RECEIVED de uma cobrança já baixada pelo cartão confirmado: informativo, nunca 2ª baixa.
create function private.eva_finance_asaas_inbox_card_received(p_empresa uuid, p_account_ref text)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_cartao_confirmado') then return 0; end if;
  update private.eva_finance_asaas_event_inbox i
     set status = 'IGNORED', hold_reason = 'informational:received_after_confirmed', processed_at = now()
   where i.empresa_id = p_empresa and i.account_ref = p_account_ref and i.status = 'HELD'
     and i.hold_reason = 'payment_already_processed' and i.normalized_event->>'eventType' = 'PAYMENT_RECEIVED'
     and exists (select 1 from private.eva_finance_asaas_event_inbox c
                  where c.empresa_id = i.empresa_id and c.account_ref = i.account_ref and c.status = 'PROCESSED'
                    and c.normalized_event->>'eventType' = 'PAYMENT_CONFIRMED'
                    and c.normalized_event->>'paymentId' = i.normalized_event->>'paymentId'
                    and c.normalized_event->>'grossAmountCents' = i.normalized_event->>'grossAmountCents');
  get diagnostics v_count = row_count;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_inbox_card_received(uuid, text) from public, anon, authenticated, service_role;

-- ── 2. PIX do plano vence no mínimo em D+1 ───────────────────────────────────────────────
create function private.eva_cobranca_pix_min_due(p_empresa uuid)
returns date language sql stable security definer set search_path='' as $$
  select public.eva_today()
    + case when private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono') then 1 else 0 end;
$$;
revoke all on function private.eva_cobranca_pix_min_due(uuid) from public, anon, authenticated, service_role;

select private.eva_finance_live_patch('public.eva_patient_plan_prepare(jsonb)'::regprocedure,
$o$values(installment_id,t.empresa_id,contract_id,1,(pg_catalog.now() at time zone 'America/Sao_Paulo')::date,o.amount_cents,'pending','eva_patient_plan',cmd_id::text||':1');$o$,
$n$values(installment_id,t.empresa_id,contract_id,1,private.eva_cobranca_pix_min_due(t.empresa_id),o.amount_cents,'pending','eva_patient_plan',cmd_id::text||':1');$n$);

-- PIX avulsos (dono: D+1 sem exceção): upgrade, anual e consulta paga, na parcela e na cobrança.
select private.eva_finance_live_patch('public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)'::regprocedure,
$o$values(c.empresa_id,c.id,installment_no,today,(q->>'prorataCents')::bigint,'pending','eva_patient_plan_upgrade',upgrade_id::text)$o$,
$n$values(c.empresa_id,c.id,installment_no,private.eva_cobranca_pix_min_due(c.empresa_id),(q->>'prorataCents')::bigint,'pending','eva_patient_plan_upgrade',upgrade_id::text)$n$);
select private.eva_finance_live_patch('public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)'::regprocedure,
$o$'eva-contract-charge:'||installment_id::text,(q->>'prorataCents')::bigint,today);$o$,
$n$'eva-contract-charge:'||installment_id::text,(q->>'prorataCents')::bigint,private.eva_cobranca_pix_min_due(c.empresa_id));$n$);
select private.eva_finance_live_patch('public.eva_patient_plan_annual_request(uuid,text,bigint,text)'::regprocedure,
$o$values(c.empresa_id,c.id,installment_no,today,(q->>'totalCents')::bigint,'pending','eva_patient_plan_annual',annual_id::text)$o$,
$n$values(c.empresa_id,c.id,installment_no,private.eva_cobranca_pix_min_due(c.empresa_id),(q->>'totalCents')::bigint,'pending','eva_patient_plan_annual',annual_id::text)$n$);
select private.eva_finance_live_patch('public.eva_patient_plan_annual_request(uuid,text,bigint,text)'::regprocedure,
$o$'eva-contract-charge:'||installment_id::text,(q->>'totalCents')::bigint,today);$o$,
$n$'eva-contract-charge:'||installment_id::text,(q->>'totalCents')::bigint,private.eva_cobranca_pix_min_due(c.empresa_id));$n$);
select private.eva_finance_live_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$values(c.empresa_id,c.id,installment_no,today,p_expected_cents,'pending','eva_clinic_paid_consultation',consultation_id::text)$o$,
$n$values(c.empresa_id,c.id,installment_no,private.eva_cobranca_pix_min_due(c.empresa_id),p_expected_cents,'pending','eva_clinic_paid_consultation',consultation_id::text)$n$);
select private.eva_finance_live_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$'eva-contract-charge:'||installment_id::text,p_expected_cents,today);$o$,
$n$'eva-contract-charge:'||installment_id::text,p_expected_cents,private.eva_cobranca_pix_min_due(c.empresa_id));$n$);
-- Cobrança nova na fila (multa, fatura pós-paga): vence no mínimo em D+1, nunca hoje.
select private.eva_finance_live_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure,
$o$n2.amount_cents,greatest(n2.due_date,v_today)$o$,
$n$n2.amount_cents,greatest(n2.due_date,private.eva_cobranca_pix_min_due(p_empresa_id))$n$);
-- Cobrança parada que vai ser reenviada: o novo vencimento também respeita o mínimo.
select private.eva_finance_live_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure,
$o$    if v_mode='DISPATCH' and g.due_date<v_today then
      update private.eva_finance_contract_provider_charges set due_date=v_today where id=g.id;
      g.due_date:=v_today;$o$,
$n$    if v_mode='DISPATCH' and g.due_date<private.eva_cobranca_pix_min_due(g.empresa_id) then
      update private.eva_finance_contract_provider_charges set due_date=private.eva_cobranca_pix_min_due(g.empresa_id) where id=g.id;
      g.due_date:=private.eva_cobranca_pix_min_due(g.empresa_id);$n$);

-- SECURITY DEFINER (justificativa): como antes, grava a parcela do rascunho e o ledger; sem EXECUTE para papéis da API.
create or replace function private.eva_patient_plan_refresh_draft_due_date(p_contract_id uuid, p_actor_user_id uuid, p_product_id uuid)
returns date language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; n public.eva_finance_installments; v_due date;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id for update;
 if c.id is null or c.status is distinct from 'draft' or c.cancelled_at is not null
  or not coalesce(c.commercial_snapshot ? 'patientPlan',false) then return null; end if;
 -- 20261031230400: com eva.cobranca_regras_dono, o PIX vence no mínimo amanhã; sem a flag, hoje.
 v_due:=private.eva_cobranca_pix_min_due(c.empresa_id);
 select * into n from public.eva_finance_installments where contract_id=c.id and empresa_id=c.empresa_id
  order by installment_number limit 1 for update;
 if n.id is null or n.status is distinct from 'pending' or n.external_charge_id is not null
  or n.due_date>=v_due
  or exists(select 1 from private.eva_finance_accepted_sale_checkout_intents i where i.installment_id=n.id or i.contract_id=c.id)
  or exists(select 1 from private.eva_patient_plan_subscriptions s where s.contract_id=c.id) then
  return n.due_date; end if;
 update public.eva_finance_installments set due_date=v_due,updated_at=now() where id=n.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(c.empresa_id,p_product_id,'finance.contract',c.id,'PATIENT_PLAN_DRAFT_DUE_DATE_REFRESHED','FINANCE_CONTROL',
  jsonb_build_object('installmentId',n.id,'previousDueDate',n.due_date,'newDueDate',v_due,'source','eva_patient_plan_resume'),
  p_actor_user_id);
 return v_due;
end; $$;
revoke all on function private.eva_patient_plan_refresh_draft_due_date(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

drop function private.eva_finance_live_patch(regprocedure, text, text);

-- ── 3. Seletor da caixa do Asaas: passos novos, cada um atrás da flag ────────────────────
-- Igual ao de 20261007215218 com as flags desligadas (mesmo recibo). Os passos novos rodam sob a
-- mesma trava do processador canônico (advisory de transação, reentrante); sem a trava, nada.
create or replace function public.eva_finance_asaas_payment_inbox_process_scoped(
 p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 25
) returns jsonb language plpgsql security definer set search_path='' as $$
declare previous_scope text:=current_setting('eva.asaas_inbox_scope',true); result jsonb;
 v_orphan boolean; v_info boolean; v_dono boolean; v_card boolean; v_locked boolean:=false;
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
 v_dono:=private.eva_chips_flag(p_empresa_id,'eva.cobranca_regras_dono')
   and private.eva_chips_flag(p_empresa_id,'eva.cobranca_cancelamento_automatico');
 if v_orphan or v_info or v_dono or v_card then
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

notify pgrst, 'reload schema';
commit;
