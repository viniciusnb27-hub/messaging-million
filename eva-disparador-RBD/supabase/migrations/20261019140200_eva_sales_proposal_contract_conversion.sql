-- Seller proposal -> contract (owner, 2026-10-16): the seller only
-- pre-assembles (private.eva_sales_proposals, 20261019130000); the customer
-- accepts it in the portal Financeiro tab, under the current Terms of Use
-- (20261019140000), and this creates the contract. The plan is confirmed only
-- when the contract activates (first confirmed payment, or first post-paid
-- billing acceptance, 20261019140100); then the proposal becomes CONFIRMED.
--
-- * PERSON plans, and Empresa 1-4 vidas at the catalog price, go through the
--   existing self-checkout preparation (same catalog, offer approval, slots and
--   Asaas checkout); the customer then pays in the portal.
-- * Post-paid companies get a draft POSTPAID contract; the in-app billing
--   acceptance then activates it and issues the invoices.
-- * Prepaid companies outside the 1-4 catalog are refused: there is no
--   checkout for tier prices yet.
-- * The contract belongs to the proposal's CRM lead (source_lead_id =
--   proposal.lead_id, so the revenda/franchise origin trigger attributes it),
--   which must be the lead already linked to the patient's portal account;
--   otherwise staff must reconcile the identity first.
-- No provider call, no charge.
begin;

create function public.eva_patient_sales_proposal_accept(p_proposal_id uuid, p_terms_version_id text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; p private.eva_sales_proposals; c public.eva_finance_contracts;
  n public.eva_finance_installments; customer public.eva_finance_customers; ip public.eva_identity_profiles;
  v_terms text; prepared jsonb; v_contract uuid:=gen_random_uuid(); v_company boolean;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(),false)
    or not coalesce(private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
      'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))),false) then
    raise exception 'patient_proposal_access_denied' using errcode='42501';
  end if;
  v_terms:=private.eva_patient_terms_accepted_version(uid);
  if v_terms is null then raise exception 'patient_terms_acceptance_required' using errcode='42501'; end if;
  if p_terms_version_id is distinct from v_terms then raise exception 'patient_terms_version_mismatch' using errcode='22023'; end if;
  scope:=private.eva_patient_plan_scope(uid,false);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sales-proposal-accept:'||coalesce(p_proposal_id::text,''),0));
  -- Replay: an already accepted proposal returns its own contract.
  select * into p from private.eva_sales_proposals where id=p_proposal_id;
  if p.status in ('ACCEPTED','CONFIRMED') then
    select * into c from public.eva_finance_contracts where id=p.contract_id;
    if c.id is null or c.source_lead_id is distinct from (scope->>'clientId')::uuid then
      raise exception 'patient_proposal_access_denied' using errcode='42501';
    end if;
    select * into n from public.eva_finance_installments where contract_id=c.id order by installment_number limit 1;
    return jsonb_build_object('proposalId',p.id,'contractId',c.id,'installmentId',n.id,'billingMode',c.billing_mode,
      'next',case when p.status='CONFIRMED' then 'NONE' when c.billing_mode='POSTPAID' then 'ACCEPT_BILLING' else 'PAY' end,
      'replayed',true,'externalEffects',false);
  end if;
  -- SENT, not expired, and the caller's CPF is the proposal's holder.
  p:=private.eva_sales_proposal_for_patient(uid,p_proposal_id);
  if p.empresa_id is distinct from (scope->>'empresaId')::uuid then
    raise exception 'patient_proposal_access_denied' using errcode='42501';
  end if;
  if p.lead_id is distinct from (scope->>'clientId')::uuid then
    raise exception 'sales_proposal_lead_mismatch' using errcode='42501';
  end if;
  v_company:=p.customer_kind='COMPANY';
  if not v_company or (p.billing_mode='PREPAID' and p.lives between 1 and 4 and p.unit_amount_cents=3990) then
    prepared:=public.eva_patient_plan_prepare(jsonb_build_object(
      'plan_code',case when v_company then 'COMPANY_'||p.lives else p.plan_code end,
      'dependent_cpfs','[]'::jsonb,'idempotency_key',p.id::text)
      ||case when v_company then jsonb_build_object('company',jsonb_build_object('cnpj',p.company_cnpj_digits,
        'name',btrim(p.company_legal_name))) else '{}'::jsonb end);
    select * into c from public.eva_finance_contracts where id=(prepared->>'contractId')::uuid;
    -- The catalog price must be the price the seller showed.
    if c.id is null or c.gross_amount_cents is distinct from p.monthly_amount_cents then
      raise exception 'sales_proposal_price_mismatch' using errcode='22023';
    end if;
    perform private.eva_sales_proposal_mark_accepted(p.id,c.id);
    return jsonb_build_object('proposalId',p.id,'contractId',c.id,'installmentId',prepared->>'installmentId',
      'billingMode','PREPAID','next','PAY','replayed',false,'externalEffects',false);
  end if;
  if p.billing_mode<>'POSTPAID' then
    raise exception 'sales_proposal_prepaid_company_unavailable' using errcode='42501';
  end if;
  select * into ip from public.eva_identity_profiles where user_id=uid;
  select * into customer from public.eva_finance_customers
    where empresa_id=p.empresa_id and document=p.company_cnpj_digits for update;
  if customer.id is not null and (customer.source_lead_id is distinct from (scope->>'clientId')::uuid
    or customer.status is distinct from 'active' or customer.person_kind is distinct from 'company') then
    raise exception 'patient_plan_customer_conflict' using errcode='42501';
  end if;
  if customer.id is null then
    insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,document,email,phone,source_lead_id,legacy_source,legacy_id)
    values(p.empresa_id,'company',btrim(p.company_legal_name),p.company_cnpj_digits,ip.email,ip.phone,
      (scope->>'clientId')::uuid,'eva_sales_proposal','company:'||p.company_cnpj_digits)
    returning * into customer;
  end if;
  insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,seller_user_id,contract_number,status,
    gross_amount_cents,billing_interval,payment_terms,billing_mode,lives_count,monthly_amount_cents,legacy_source,legacy_id)
  values(v_contract,p.empresa_id,customer.id,p.lead_id,p.seller_user_id,'EVA-PROPOSAL-'||p.id,'draft',
    p.monthly_amount_cents,'monthly','recurring','POSTPAID',p.lives,p.monthly_amount_cents,'eva_sales_proposal',p.id::text);
  -- Merged after insert: the commercial-snapshot capture trigger may replace
  -- the inserted snapshot for leads with a commercial assignment.
  update public.eva_finance_contracts set commercial_snapshot=commercial_snapshot||jsonb_build_object(
    'lives',p.lives,'offer',jsonb_build_object('sale_product_id',scope->>'productId','source','eva_sales_proposal'),
    'salesProposal',jsonb_build_object('proposalId',p.id,'revision',p.revision,'customerKind',p.customer_kind,
      'planCode',p.plan_code,'lives',p.lives,'unitAmountCents',p.unit_amount_cents,'monthlyAmountCents',p.monthly_amount_cents,
      'priceTier',p.price_tier,'billingMode',p.billing_mode,'nr1Interest',p.nr1_interest,
      'companyCnpj',p.company_cnpj_digits,'companyName',btrim(p.company_legal_name),'sellerUserId',p.seller_user_id)),
    updated_at=now()
  where id=v_contract;
  perform private.eva_sales_proposal_mark_accepted(p.id,v_contract);
  return jsonb_build_object('proposalId',p.id,'contractId',v_contract,'installmentId',null,'billingMode','POSTPAID',
    'next','ACCEPT_BILLING','replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_sales_proposal_accept(uuid,text) from public,anon,service_role;
grant execute on function public.eva_patient_sales_proposal_accept(uuid,text) to authenticated;

-- Activation (fidelity start) confirms the proposal behind the contract.
create function private.eva_sales_proposal_contract_activated()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_sales_proposal_mark_confirmed(new.id);
  return null;
end; $$;
revoke all on function private.eva_sales_proposal_contract_activated() from public,anon,authenticated,service_role;
create trigger trg_eva_sales_proposal_contract_activated
  after update of fidelity_starts_on on public.eva_finance_contracts
  for each row when (old.fidelity_starts_on is null and new.fidelity_starts_on is not null)
  execute function private.eva_sales_proposal_contract_activated();

notify pgrst, 'reload schema';
commit;
