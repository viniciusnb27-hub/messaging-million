-- Cortesia paga consulta avulsa pelo portal (dono, 09/11/2026).
--
-- "Os cortesia tem que ser entendidos como pagante: ele só não é cobrado pela mensalidade, mas se
-- quiser pagar consulta avulsa ele pode como se fosse pagante, ele vai pagar, e o pagamento tem que
-- aparecer nessa tela." Hoje a consulta paga (20261027200000) só aceita quem tem contrato de plano
-- com assinatura (private.eva_clinic_paid_consultation_contract); a cortesia (da Diretoria, do
-- C-Level ou do cadastro) não tem contrato, cliente financeiro nem assinatura, então o portal mostra
-- "Para pagar a consulta pelo portal é preciso ter um plano ativo".
--
-- 1. Quem conta: estado financeiro do próprio titular PAGANTE com billingMode COURTESY e sem
--    contrato (private.eva_clinic_courtesy_avulsa_payer). Cortesia vencida ou desligada (CANCELADO),
--    sem plano, degustação (TRIAL), dependente e inadimplente continuam como hoje. Quem tem plano
--    próprio segue pelo contrato do plano, sem mudança.
-- 2. Preço: o mesmo da tabela única (private.eva_clinic_paid_consultation_price), sem desconto nem
--    gratuidade. A regra de preço não muda (20261028270000: cortesia paga o preço cheio).
-- 3. Como a cobrança é por contrato (parcela, cobrança no provedor, extrato do portal), a cortesia
--    ganha, no primeiro PIX, um contrato só de consultas avulsas: status completed (nunca conta como
--    plano ativo, mensalidade, MRR, régua ou cobertura; não trava a compra de um plano depois),
--    sem parcela de mensalidade, sem assinatura, valor 0, oferta "Consulta avulsa (cortesia)"
--    pausada e ligada ao produto (o extrato do portal lista as parcelas por oferta do produto).
--    Um contrato por cliente (legacy_source eva_clinic_courtesy_avulsa, legacy_id = cliente). O
--    cliente financeiro é o mesmo da compra de plano (CPF da identidade do portal); sem CPF válido
--    o pedido é recusado (patient_consultation_identity_incomplete). Sem vendedor no contrato.
-- 4. Conta do provedor: a conta de cobrança do contrato, se houver; senão a única conta usada
--    pelas assinaturas do portal na empresa. Mais de uma ou nenhuma: patient_consultation_provider_unavailable.
--    O claim confere de novo com a conexão da Edge (inalterado).
-- 5. Flag nova eva.clinic_courtesy_paid_consultation, DESLIGADA. Desligada, nada muda.
-- 6. O benefício de colaborador também gera billingMode COURTESY sem contrato, então o colaborador
--    passa a poder pagar consulta avulsa pelo portal do mesmo jeito: preço cheio da tabela única,
--    sem desconto. Aceito pela revisão (09/11/2026); o benefício continua isentando só a mensalidade.
--
-- dono: a Diretoria liga e desliga eva.clinic_courtesy_paid_consultation por empresa (MobiMedical).
--
-- Remendos no corpo vivo (mesmo padrão de 20261031230400/20261106160000): contexto e pedido da
-- consulta paga. Nada mais é redefinido; Edge, claim, worker, gatilho de pago e extrato seguem iguais.
--
-- SECURITY: as funções novas são private, SECURITY INVOKER e sem EXECUTE para nenhum papel da API;
-- só são chamadas de dentro das RPCs SECURITY DEFINER já existentes, que autorizam o paciente
-- (sessão do portal, prova do BFF, dono do pedido). Nenhuma chamada a provedor, segredo ou PIX aqui.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.clinic_courtesy_paid_consultation', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- 1. A cortesia ativa do próprio titular, sem contrato, com a flag ligada.
create function private.eva_clinic_courtesy_avulsa_payer(p_empresa_id uuid, p_product_id uuid, p_client_id uuid)
returns boolean language plpgsql stable security invoker set search_path = '' as $$
declare st jsonb;
begin
  if p_empresa_id is null or p_product_id is null or p_client_id is null
     or not coalesce(private.eva_chips_flag(p_empresa_id, 'eva.clinic_courtesy_paid_consultation'), false) then
    return false;
  end if;
  st := private.eva_patient_plan_financial_state(p_empresa_id, p_product_id, p_client_id);
  return coalesce(st->>'financialStatus' = 'PAGANTE' and st->>'billingMode' = 'COURTESY'
    and coalesce(st->>'role', 'holder') = 'holder' and st->>'contractId' is null, false);
end; $$;
revoke all on function private.eva_clinic_courtesy_avulsa_payer(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_clinic_courtesy_avulsa_vehicle(p_contract_id uuid)
returns boolean language sql stable security invoker set search_path = '' as $$
  select exists(select 1 from public.eva_finance_contracts c
    where c.id = p_contract_id and c.legacy_source = 'eva_clinic_courtesy_avulsa');
$$;
revoke all on function private.eva_clinic_courtesy_avulsa_vehicle(uuid)
  from public, anon, authenticated, service_role;

-- 2. O contrato só de consultas avulsas (criado uma vez por cliente, reaproveitado depois).
create function private.eva_clinic_courtesy_avulsa_contract(p_empresa_id uuid, p_product_id uuid,
  p_client_id uuid, p_user_id uuid)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare k public.eva_finance_contracts; ip public.eva_identity_profiles; cu public.eva_finance_customers;
  v_doc text; v_offer uuid; v_account uuid; v_id uuid := gen_random_uuid(); v_snapshot jsonb;
begin
  select * into k from public.eva_finance_contracts
   where empresa_id = p_empresa_id and legacy_source = 'eva_clinic_courtesy_avulsa' and legacy_id = p_client_id::text
   for update;
  if k.id is not null then
    if k.source_lead_id is distinct from p_client_id or k.status <> 'completed' or k.cancelled_at is not null then
      raise exception 'patient_consultation_access_denied' using errcode = '42501';
    end if;
    return k.id;
  end if;

  select * into ip from public.eva_identity_profiles where user_id = p_user_id and status = 'active';
  v_doc := regexp_replace(coalesce(ip.cpf_digits, ''), '[^0-9]', '', 'g');
  if ip.user_id is null or not coalesce(private.eva_clinic_valid_cpf(v_doc), false)
     or nullif(btrim(ip.display_name), '') is null then
    raise exception 'patient_consultation_identity_incomplete' using errcode = '42501';
  end if;
  -- O mesmo cliente financeiro da compra de plano (20261007170603): por CPF, do próprio cliente.
  select * into cu from public.eva_finance_customers where empresa_id = p_empresa_id and document = v_doc for update;
  if cu.id is not null and (cu.source_lead_id is distinct from p_client_id or cu.status is distinct from 'active') then
    raise exception 'patient_consultation_access_denied' using errcode = '42501';
  end if;
  if cu.id is null then
    insert into public.eva_finance_customers(empresa_id, person_kind, legal_name, document, email, phone,
      source_lead_id, legacy_source, legacy_id)
    values (p_empresa_id, 'person', btrim(ip.display_name), v_doc, nullif(btrim(ip.email), ''),
      nullif(btrim(ip.phone), ''), p_client_id, 'eva_clinic_courtesy_avulsa', p_client_id::text)
    returning * into cu;
  end if;

  -- Oferta pausada só para o extrato achar o produto; nunca é vendida.
  insert into public.eva_finance_offers(empresa_id, name, billing_interval, amount_cents, active,
    legacy_source, legacy_id, sale_product_id)
  values (p_empresa_id, 'Consulta avulsa (cortesia)', 'one_time', 0, false,
    'eva_clinic_courtesy_avulsa', p_product_id::text, p_product_id)
  on conflict (empresa_id, legacy_source, legacy_id) do nothing;
  select o.id into strict v_offer from public.eva_finance_offers o
   where o.empresa_id = p_empresa_id and o.legacy_source = 'eva_clinic_courtesy_avulsa' and o.legacy_id = p_product_id::text
     and o.sale_product_id = p_product_id;

  -- Empresa que cobra pela própria conta: o contrato nasce nela (guarda de conta de cobrança).
  select a.id into v_account from private.eva_billing_accounts a
   where a.empresa_id = p_empresa_id and a.owner_kind = 'customer' and a.status = 'active' and a.gateway = 'asaas'
   order by a.created_at, a.id limit 1;

  v_snapshot := jsonb_build_object('offer', jsonb_build_object('id', v_offer, 'sale_product_id', p_product_id),
    'customerId', cu.id, 'leadId', p_client_id, 'clinicCourtesyAvulsa', true);
  insert into public.eva_finance_contracts(id, empresa_id, customer_id, offer_id, source_lead_id, contract_number, status,
    gross_amount_cents, billing_interval, payment_terms, legacy_source, legacy_id, commercial_snapshot, billing_account_id)
  values (v_id, p_empresa_id, cu.id, v_offer, p_client_id, 'EVA-CORTESIA-AVULSA-' || p_client_id, 'completed',
    0, 'one_time', 'upfront', 'eva_clinic_courtesy_avulsa', p_client_id::text, v_snapshot, v_account);
  -- Consulta avulsa de cortesia não é venda: sem vendedor nem regra comercial capturada do lead.
  update public.eva_finance_contracts set seller_user_id = null, commercial_snapshot = v_snapshot
   where id = v_id and (seller_user_id is not null or commercial_snapshot is distinct from v_snapshot);
  return v_id;
end; $$;
revoke all on function private.eva_clinic_courtesy_avulsa_contract(uuid, uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

-- Mesmas guardas de private.eva_patient_contract_holder (sessão do portal + prova do BFF), para o
-- titular da própria sessão.
create function private.eva_clinic_courtesy_avulsa_holder(p_user_id uuid)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare scope jsonb; v_empresa uuid; v_product uuid; v_client uuid;
begin
  if p_user_id is null or p_user_id is distinct from auth.uid()
     or not coalesce(private.eva_patient_auth_session_allowed(), false)
     or not coalesce(private.eva_patient_plan_native_actor(p_user_id, jsonb_build_object(
       'nativeSessionId', auth.jwt()->>'session_id',
       'nativeProof', coalesce(nullif(current_setting('request.headers', true), '')::jsonb->>'x-eva-patient-proof', ''))), false) then
    raise exception 'patient_consultation_access_denied' using errcode = '42501';
  end if;
  scope := private.eva_patient_plan_scope(p_user_id, false);
  v_empresa := (scope->>'empresaId')::uuid;
  v_product := (scope->>'productId')::uuid;
  v_client := (scope->>'clientId')::uuid;
  if not private.eva_clinic_courtesy_avulsa_payer(v_empresa, v_product, v_client) then
    raise exception 'patient_consultation_requires_plan' using errcode = '42501';
  end if;
  return private.eva_clinic_courtesy_avulsa_contract(v_empresa, v_product, v_client, p_user_id);
end; $$;
revoke all on function private.eva_clinic_courtesy_avulsa_holder(uuid)
  from public, anon, authenticated, service_role;

-- 4. Conta do provedor da cobrança avulsa (o claim confere com a conexão da Edge).
create function private.eva_clinic_courtesy_avulsa_account_ref(p_contract_id uuid)
returns text language plpgsql stable security invoker set search_path = '' as $$
declare c public.eva_finance_contracts; v_ref text; v_refs integer;
begin
  select * into c from public.eva_finance_contracts where id = p_contract_id;
  if c.billing_account_id is not null then
    select a.account_ref into v_ref from private.eva_billing_accounts a where a.id = c.billing_account_id;
  else
    select count(distinct s.account_ref)::integer, max(s.account_ref) into v_refs, v_ref
      from private.eva_patient_plan_subscriptions s
     where s.empresa_id = c.empresa_id and nullif(btrim(s.account_ref), '') is not null;
    if v_refs <> 1 then v_ref := null; end if;
  end if;
  if nullif(btrim(v_ref), '') is null then
    raise exception 'patient_consultation_provider_unavailable' using errcode = '55000';
  end if;
  return v_ref;
end; $$;
revoke all on function private.eva_clinic_courtesy_avulsa_account_ref(uuid)
  from public, anon, authenticated, service_role;

-- Remendo do corpo vivo: o trecho tem de existir uma única vez.
create function private.eva_cortesia_avulsa_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql security invoker set search_path = '' as $$
declare d text := pg_get_functiondef(p_target); n integer;
begin
  n := (length(d) - length(replace(d, p_old, ''))) / greatest(length(p_old), 1);
  if n <> 1 then
    raise exception 'eva_cortesia_avulsa_patch: % ocorrência(s) do trecho em %', n, p_target;
  end if;
  execute replace(d, p_old, p_new);
end; $$;

-- Contexto: a cortesia vê o botão de pagar, com o mesmo preço.
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure,
$o$scope jsonb; contract_id uuid; price jsonb;$o$,
$n$scope jsonb; contract_id uuid; price jsonb; v_courtesy boolean := false;$n$);
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure,
$o$contract_id:=private.eva_clinic_paid_consultation_contract((scope->>'empresaId')::uuid,(scope->>'clientId')::uuid);$o$,
$n$contract_id:=private.eva_clinic_paid_consultation_contract((scope->>'empresaId')::uuid,(scope->>'clientId')::uuid);
 -- Cortesia (20261115740000): só a mensalidade é isenta; a consulta avulsa é paga como pagante.
 if contract_id is null then
  v_courtesy:=private.eva_clinic_courtesy_avulsa_payer((scope->>'empresaId')::uuid,
   coalesce(r.product_id,(scope->>'productId')::uuid),(scope->>'clientId')::uuid);
 end if;$n$);
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure,
$o$'payable',contract_id is not null,'reason',case when contract_id is null then 'REQUIRES_PLAN' end,$o$,
$n$'payable',contract_id is not null or v_courtesy,'reason',case when contract_id is null and not v_courtesy then 'REQUIRES_PLAN' end,
  'courtesy',v_courtesy,$n$);

-- Pedido: a cortesia usa o contrato só de consultas; plano próprio segue igual.
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$if v_contract is null then raise exception 'patient_consultation_requires_plan' using errcode='42501'; end if;$o$,
$n$if v_contract is null and private.eva_clinic_courtesy_avulsa_payer(r.empresa_id,
   coalesce(r.product_id,(scope->>'productId')::uuid),(scope->>'clientId')::uuid) then
  -- Cortesia (20261115740000): só a mensalidade é isenta; a consulta avulsa é paga como pagante.
  v_contract:=private.eva_clinic_courtesy_avulsa_holder(uid);
 end if;
 if v_contract is null then raise exception 'patient_consultation_requires_plan' using errcode='42501'; end if;$n$);
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$c:=private.eva_patient_contract_holder(v_contract);$o$,
$n$if private.eva_clinic_courtesy_avulsa_vehicle(v_contract) then
  select * into c from public.eva_finance_contracts where id=v_contract;
 else
  c:=private.eva_patient_contract_holder(v_contract);
 end if;$n$);
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;$o$,
$n$product:=coalesce((c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid,c.product_id);$n$);
select private.eva_cortesia_avulsa_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
$o$select * into strict s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;$o$,
$n$if private.eva_clinic_courtesy_avulsa_vehicle(c.id) then
  s.account_ref:=private.eva_clinic_courtesy_avulsa_account_ref(c.id);
 else
  select * into strict s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
 end if;$n$);

drop function private.eva_cortesia_avulsa_patch(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
