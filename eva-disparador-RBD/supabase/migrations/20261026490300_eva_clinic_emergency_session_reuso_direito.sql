-- Sessão de vídeo ACTIVE só é reaproveitada se o direito ainda vale (revisão de 25/10, item 9).
--
-- O #831 (20261026300000) já encurtou a janela de reaproveitamento (45 min, ou OPEN confirmado
-- na LSX nos últimos 15 min, teto de 6 h). Faltava rechecar o direito: o wrapper
-- public.eva_clinic_emergency_session_claim pulava a verificação quando havia sessão viva, e o
-- claim antigo devolvia o mesmo link mesmo se o pagamento tivesse sido estornado, a cortesia
-- encerrada ou a degustação vencida.
--
-- Agora, logo depois da expiração por idade, o wrapper expira a sessão ACTIVE cujo direito caiu:
-- * PAID: o direito da sessão (eva_clinic_entitlements) precisa estar ACTIVE e dentro da validade,
--   e continuar provado: ou ainda está em private.eva_clinic_received_pa_entitlement_ids (plano,
--   cortesia, benefício, pós-pago, degustação), ou é um recebimento Asaas confirmado sem revisão
--   (estorno/chargeback). O uso já gasto nesta sessão não conta contra ela.
-- * TRIAL (consulta grátis 207 antiga): a degustação VERIFIED com o vínculo LSX ACTIVE no plano
--   207, o mesmo vínculo que o wrapper exige para abrir.
-- Sem direito: a sessão vira EXPIRED, o link é apagado, o evento diz o motivo e o uso não é
-- devolvido (o direito acabou). O fluxo segue como pedido novo: com outro direito válido abre
-- outra sessão; sem nenhum, o portal mostra os planos (clinic_payment_received_required).
-- Sem chamada à LSX, segredo ou cobrança.
begin;

-- O direito da sessão ainda vale? Sem EXECUTE para os papéis da API: só o wrapper DEFINER chama.
create function private.eva_clinic_emergency_session_right_ok(s private.eva_clinic_emergency_sessions)
returns boolean language plpgsql stable set search_path='' as $$
declare e public.eva_clinic_entitlements; t private.eva_clinic_trial_provisionings;
begin
  if s.id is null then return false; end if;
  if s.access_kind='TRIAL' then
    select * into t from private.eva_clinic_trial_provisionings x where x.empresa_id=s.empresa_id and x.product_id=s.product_id
      and x.client_id=s.beneficiary_client_id and x.status='VERIFIED';
    return t.id is not null and exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=t.empresa_id
      and b.product_id=t.product_id and b.client_id=t.client_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE'
      and b.provider_client_ref_hash=t.cpf_sha256 and b.metadata->>'trialId'=t.id::text and b.metadata->>'receiptHash'=t.receipt_hash
      and b.metadata->>'providerPlanId'='207');
  end if;
  if s.entitlement_id is null then return false; end if;
  select * into e from public.eva_clinic_entitlements where id=s.entitlement_id;
  if e.id is null or e.empresa_id<>s.empresa_id or e.product_id<>s.product_id or e.client_id<>s.beneficiary_client_id
    or e.entitlement_type<>'PA' or e.status<>'ACTIVE' or e.valid_from>now()
    or (e.valid_until is not null and e.valid_until<now()) then return false; end if;
  return exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(s.empresa_id,s.product_id,s.beneficiary_client_id) r(id)
      where r.id=e.id)
    or exists(select 1 from private.eva_clinic_received_entitlements ce
      join public.eva_finance_payments pay on pay.id=ce.payment_id and pay.status='confirmed' and pay.provider='asaas'
      join private.eva_finance_asaas_event_inbox inbox on inbox.id=ce.inbox_id and inbox.empresa_id=s.empresa_id
      where ce.entitlement_id=e.id
        and not exists(select 1 from private.eva_finance_asaas_event_inbox reversal
          where reversal.empresa_id=s.empresa_id and reversal.account_ref=inbox.account_ref
            and reversal.normalized_event->>'paymentId'=pay.provider_payment_id
            and reversal.normalized_event->>'category'='REVIEW_REQUIRED'));
end; $$;
revoke all on function private.eva_clinic_emergency_session_right_ok(private.eva_clinic_emergency_sessions) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): expira sessões em private.eva_clinic_emergency_sessions e grava
-- o evento; só é chamada pelo wrapper DEFINER do claim, sem EXECUTE para nenhum papel da API.
create function private.eva_clinic_emergency_session_expire_unentitled(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; expired integer:=0;
begin
  for s in select * from private.eva_clinic_emergency_sessions
    where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id and status='ACTIVE'
    for update
  loop
    if private.eva_clinic_emergency_session_right_ok(s) then continue; end if;
    update private.eva_clinic_emergency_sessions set status='EXPIRED',magic_link=null,safe_error='session_right_revoked',
      finished_at=now(),updated_at=now() where id=s.id;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
    values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.expired','SYSTEM_RECONCILIATION',
      jsonb_build_object('accessKind',s.access_kind,'consultationCode',s.consultation_code,'ageLimit',null,
        'motivo','direito_revogado_antes_do_reuso','clinicalCompleted',null,'usageRestored',false),s.actor_user_id);
    expired:=expired+1;
  end loop;
  return expired;
end; $$;
revoke all on function private.eva_clinic_emergency_session_expire_unentitled(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- O wrapper rechecha o direito logo depois da expiração por idade (trecho exato de
-- 20261019120000; dono, ACL, DEFINER e search_path iguais).
do $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text; marker text;
  t regprocedure:='public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)'::regprocedure;
begin
  marker:='perform private.eva_clinic_emergency_session_expire_stale(p_empresa_id,p_product_id,p_beneficiary_client_id);';
  select * into strict b from pg_catalog.pg_proc where oid=t;
  d:=pg_catalog.pg_get_functiondef(t);
  if (length(d)-length(replace(d,marker,'')))/length(marker)<>1 then
    raise exception 'emergency_session_reuse_right_patch_mismatch'; end if;
  execute replace(d,marker,marker||E'\n perform private.eva_clinic_emergency_session_expire_unentitled(p_empresa_id,p_product_id,p_beneficiary_client_id);');
  select * into strict a from pg_catalog.pg_proc where oid=t;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'emergency_session_reuse_right_security_changed'; end if;
end $$;

notify pgrst,'reload schema';
commit;
