-- eva_ads_cliente_ativo_20261031 (F15, marco 39): quando o lead vira Cliente ativo, a Eva enfileira a
-- conversão "ClienteAtivo" para Meta (Conversions API, evento padrão Subscribe) e Google (conversão
-- offline), com a origem/UTM do lead. Tudo atrás da flag eva.ads_conversions (já existe, desligada).
--
-- Cliente ativo = status único PAGANTE (eva_client_status_resolve; o funil leva PAGANTE ao estágio
-- CLIENTE_ATIVO). O gatilho é o status.changed com status_after='PAGANTE'; os demais status.changed
-- são ignorados. Uma vez por lead (dedupe_ref lead:<id>). Não tem valor: o valor continua no Purchase.
--
-- O que muda: (1) o valor 'ClienteAtivo' passa a valer nas duas colunas conversion; (2) linha no mapa
-- de eventos; (3) private.eva_ads_conversion_resolve ganha o ramo ClienteAtivo (mesmo corpo de
-- 20261026320000 mais o ramo). Sem tabela nova, sem RPC nova, sem GRANT novo. Nenhum provedor é
-- chamado e nenhum segredo é lido aqui. Área sensível (anúncios + dado do cliente): revisão humana LGPD.

begin;

alter table private.eva_ads_conversion_event_map drop constraint if exists eva_ads_conversion_event_map_conversion_check;
alter table private.eva_ads_conversion_event_map add constraint eva_ads_conversion_event_map_conversion_check
 check(conversion in ('Lead','CompleteRegistration','StartTrial','Purchase','ClienteAtivo'));
alter table private.eva_ads_conversion_jobs drop constraint if exists eva_ads_conversion_jobs_conversion_check;
alter table private.eva_ads_conversion_jobs add constraint eva_ads_conversion_jobs_conversion_check
 check(conversion in ('Lead','CompleteRegistration','StartTrial','Purchase','ClienteAtivo'));

insert into private.eva_ads_conversion_event_map(event_type,conversion,note) values
 ('status.changed','ClienteAtivo','lead virou Cliente ativo (status_after PAGANTE); outros status são ignorados em resolve')
on conflict(event_type) do nothing;

-- Do evento ao lead, ao valor e à referência de deduplicação. Null quando não chega a um lead da empresa.
create or replace function private.eva_ads_conversion_resolve(e public.eva_event_ledger,p_conversion text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare v_lead uuid; v_value bigint; v_ref text; v_text text; v_contract uuid;
begin
 -- Cliente ativo: só a virada para PAGANTE conta; qualquer outro status.changed não é marco.
 if p_conversion='ClienteAtivo' and upper(coalesce(e.payload->>'status_after',''))<>'PAGANTE' then return null; end if;
 if p_conversion='ClienteAtivo' then
  -- Sem retroativo: evento de antes de a flag ser ligada, ou primeira resolução de status de cliente
  -- antigo pela reconciliação (sem status anterior), não é "virou Cliente ativo" agora.
  if exists(select 1 from private.eva_feature_flag_overrides o
    where o.empresa_id=e.empresa_id and o.flag_key='eva.ads_conversions' and o.updated_at>e.occurred_at) then return null; end if;
  if e.reason_code='SYSTEM_RECONCILIATION' and nullif(btrim(coalesce(e.payload->>'status_before','')),'') is null then return null; end if;
 end if;
 v_text:=coalesce(e.payload->>'lead_id',e.payload->>'leadId',e.payload->>'client_id',e.payload->>'clientId');
 if v_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_lead:=v_text::uuid; end if;
 if v_lead is null and e.aggregate_type in ('crm.lead','lead','client') then v_lead:=e.aggregate_id; end if;
 if v_lead is null and e.event_type='clinic.patient.onboarding.registered' then
  select o.client_id into v_lead from private.eva_clinic_native_patient_onboardings o where o.id=e.aggregate_id;
 end if;
 if v_lead is null and p_conversion='Purchase' then
  v_text:=coalesce(e.payload->>'contractId',e.payload->>'contract_id');
  if v_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
   v_contract:=v_text::uuid;
   select coalesce(c.source_lead_id,cu.source_lead_id) into v_lead from public.eva_finance_contracts c
    left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
    where c.id=v_contract and c.empresa_id=e.empresa_id;
  end if;
 end if;
 if v_lead is null or not exists(select 1 from public.crm_leads l where l.id=v_lead and l.empresa_id=e.empresa_id) then
  return null;
 end if;
 if p_conversion='Purchase' then
  v_text:=coalesce(e.payload->>'grossAmountCents',e.payload->>'amount_cents',e.payload->>'amountCents',e.payload->>'value_cents');
  if v_text ~ '^[0-9]{1,9}$' then v_value:=v_text::bigint; end if;
  -- Venda é dinheiro real de cliente PAGANTE: valor zero, cortesia, degustação e dependente nunca contam.
  if v_value is null or v_value<=0
   or upper(coalesce(e.payload->>'billingMode',e.payload->>'billing_mode',''))='COURTESY'
   or upper(coalesce(e.payload->>'clientStatus',e.payload->>'client_status',''))
    in ('CORTESIA','DEGUSTACAO','DEPENDENTE','CANCELADO') then
   return null;
  end if;
  v_ref:=coalesce(e.payload->>'paymentId',e.payload->>'payment_id',e.payload->>'providerPaymentId',e.payload->>'inboxId',e.id::text);
  v_ref:='payment:'||left(regexp_replace(v_ref,'[^A-Za-z0-9:_.-]','','g'),140);
 else
  v_ref:='lead:'||v_lead::text;
 end if;
 return jsonb_build_object('leadId',v_lead,'valueCents',v_value,'dedupeRef',v_ref);
end; $$;
revoke all on function private.eva_ads_conversion_resolve(public.eva_event_ledger,text) from public,anon,authenticated,service_role;
commit;
