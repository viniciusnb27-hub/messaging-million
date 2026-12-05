-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180010_luto_plan_sale.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente L5 (Luto Cruzeiro do Sul): a venda do plano passa a criar, numa
-- transação só, pedido, contrato, assinatura, beneficiários e fim da carência.
--
-- 1. gestor_private.profile_has_permission: permissão de um perfil explícito. A Edge
--    Function plan-sale chama o comando com service_role (o preço é calculado
--    nela, com o motor de packages/domain) e informa o usuário do JWT validado
--    em actorProfileId; o comando confere a permissão desse usuário.
-- 2. command_create_order: parte da versão da 0009 (permissões da 0005) e
--    passa a conferir que família, oferta, vendedor, produto, versão e preço
--    são da mesma empresa; grava billing_day, fim da carência na assinatura,
--    nos beneficiários (subscription_members), nas coberturas
--    (funeral_coverages) e nas partes do contrato (contract_parties); aceita
--    idempotencyKey e registra auditoria.
--    EXECUTE só para service_role: com a 0005, um usuário logado podia chamar
--    o RPC pelo navegador com o preço que quisesse. Nenhuma tela ou função
--    chamava o RPC direto (só packages/database, sem uso).
-- 3. command_create_billing: sem regra de divisão ativa para o produto, a
--    cobrança é criada sem divisão (decisão do dono: sem divisão automática no
--    começo). Quem tem regra ativa continua igual, e versão errada com regra
--    ativa continua dando erro. Gateway (provider) e permissões não mudam.
--
-- Carência: conta a partir da data da venda no fuso da empresa
-- (waitingPeriod.basis = SALE_DATE no snapshot da assinatura). Os dias vêm do
-- catálogo: product_versions.waiting_period_days e, por benefício,
-- product_version_benefits.waiting_period_days. Os valores reais ainda
-- dependem do cliente (o catálogo provisionado usa 0 dias).

-- ---------------------------------------------------------------------------
-- 1. Permissão de um perfil explícito
-- ---------------------------------------------------------------------------
create or replace function gestor_private.profile_has_permission(
  target_profile_id uuid,
  target_organization_id uuid,
  permission_code text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.role_permissions rp on rp.role_id = mr.role_id
    join gestor.permissions p on p.id = rp.permission_id
    where m.organization_id = target_organization_id
      and m.profile_id = target_profile_id
      and m.status = 'ACTIVE'
      and p.code = permission_code
  );
$$;

revoke all on function gestor_private.profile_has_permission(uuid, uuid, text) from public, anon, authenticated;
grant execute on function gestor_private.profile_has_permission(uuid, uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Pedido, contrato, assinatura, beneficiários e carência
-- ---------------------------------------------------------------------------
create or replace function gestor.command_create_order(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_actor uuid := nullif(input->>'actorProfileId', '')::uuid;
  v_household_id uuid := nullif(input->>'householdId', '')::uuid;
  v_offer_id uuid := nullif(input->>'offerId', '')::uuid;
  v_seller_id uuid := nullif(input->>'sellerId', '')::uuid;
  v_sales_intent_id uuid := nullif(input->>'salesIntentId', '')::uuid;
  v_proposal_id uuid := nullif(input->>'proposalId', '')::uuid;
  v_correlation_id uuid := coalesce(nullif(input->>'correlationId', '')::uuid, gen_random_uuid());
  v_idempotency_key text := nullif(btrim(coalesce(input->>'idempotencyKey', '')), '');
  v_idempotency_scope text;
  v_request_hash text;
  v_existing gestor.idempotency_keys%rowtype;
  v_billing_day integer;
  v_today date;
  v_household gestor.households%rowtype;
  v_offer gestor.offers%rowtype;
  v_version gestor.product_versions%rowtype;
  v_product gestor.products%rowtype;
  v_rule gestor.pricing_rules%rowtype;
  v_household_member gestor.household_members%rowtype;
  v_members jsonb;
  v_member jsonb;
  v_person_id uuid;
  v_member_role text;
  v_member_billable boolean;
  v_member_count integer;
  v_waiting_days integer;
  v_waiting_ends date;
  v_coverage_snapshot jsonb;
  v_subscriptions jsonb := '[]'::jsonb;
  v_result jsonb;
  order_id uuid;
  order_number text;
  item jsonb;
  order_item_id uuid;
  contract_id uuid;
  contract_number text;
  subscription_id uuid;
  contract_ids jsonb := '[]'::jsonb;
  subscription_ids jsonb := '[]'::jsonb;
  product_snapshot jsonb;
begin
  if target_org_id is null then
    raise exception using errcode = '22023', message = 'Empresa da venda não informada.';
  end if;

  -- Usuário logado chamando o RPC direto mandaria o próprio preço. A venda
  -- passa pela plan-sale (service_role), que calcula o preço no servidor.
  if auth.uid() is not null and coalesce(auth.role(), '') <> 'service_role' then
    raise exception using errcode = '42501', message = 'Sales permission required';
  end if;

  if v_actor is not null
     and not gestor_private.profile_has_permission(v_actor, target_org_id, 'sales.write') then
    raise exception using errcode = '42501', message = 'Sales permission required';
  end if;

  if jsonb_typeof(input->'items') is distinct from 'array'
     or jsonb_array_length(input->'items') = 0 then
    raise exception 'Order requires at least one item';
  end if;

  if nullif(input->>'billingDay', '') is not null then
    if (input->>'billingDay') !~ '^[0-9]{1,2}$' then
      raise exception using errcode = '22023', message = 'Dia de vencimento deve ser entre 1 e 28.';
    end if;
    v_billing_day := (input->>'billingDay')::integer;
    if v_billing_day not between 1 and 28 then
      raise exception using errcode = '22023', message = 'Dia de vencimento deve ser entre 1 e 28.';
    end if;
  end if;

  -- Repetição da mesma venda (clique duplo, nova tentativa) devolve o mesmo
  -- pedido. O resumo ignora preço e snapshot, que trazem a hora do cálculo.
  if v_idempotency_key is not null then
    if char_length(v_idempotency_key) not between 8 and 200 then
      raise exception using errcode = '22023', message = 'Chave de idempotência inválida.';
    end if;
    v_idempotency_scope := 'command_create_order:' || target_org_id::text;
    v_request_hash := md5(jsonb_build_object(
      'householdId', v_household_id,
      'offerId', v_offer_id,
      'sellerId', v_seller_id,
      'billingDay', v_billing_day,
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'productVersionId', i.value->>'productVersionId',
          'pricingRuleId', i.value->>'pricingRuleId',
          'members', i.value->'members'
        ) order by i.ordinality), '[]'::jsonb)
        from jsonb_array_elements(input->'items') with ordinality as i(value, ordinality)
      )
    )::text);

    select * into v_existing
    from gestor.idempotency_keys k
    where k.scope = v_idempotency_scope
      and k.idempotency_key = v_idempotency_key;

    if found then
      if v_existing.request_hash is distinct from v_request_hash then
        raise exception using errcode = '22023', message = 'Chave de idempotência já usada em outra venda.';
      end if;
      return v_existing.response_body || jsonb_build_object('duplicate', true);
    end if;
  end if;

  select (timezone(coalesce(o.timezone, 'America/Sao_Paulo'), now()))::date
  into v_today
  from gestor.organizations o
  where o.id = target_org_id;

  if v_today is null then
    raise exception using errcode = '22023', message = 'Empresa da venda não encontrada.';
  end if;

  select * into v_household
  from gestor.households h
  where h.id = v_household_id
    and h.organization_id = target_org_id;

  if v_household.id is null or v_household.status <> 'ACTIVE' then
    raise exception using errcode = '22023', message = 'Família não encontrada nesta empresa.';
  end if;

  select * into v_offer
  from gestor.offers o
  where o.id = v_offer_id
    and o.organization_id = target_org_id;

  if v_offer.id is null
     or v_offer.status <> 'ACTIVE'
     or v_offer.effective_from > greatest(v_today, current_date)
     or (v_offer.effective_to is not null and v_offer.effective_to < least(v_today, current_date)) then
    raise exception using errcode = '22023', message = 'Oferta não encontrada ou inativa nesta empresa.';
  end if;

  if v_seller_id is not null then
    if not exists (
      select 1 from gestor.sellers s
      where s.id = v_seller_id
        and s.organization_id = target_org_id
        and s.status = 'ACTIVE'
    ) then
      raise exception using errcode = '22023', message = 'Vendedor inválido para esta empresa.';
    end if;
  elsif v_actor is not null then
    -- Sem vendedor informado, a venda fica com o próprio usuário, se ele for vendedor.
    select s.id into v_seller_id
    from gestor.sellers s
    join gestor.employees e on e.id = s.employee_id
    join gestor.organization_memberships m on m.id = e.membership_id
    where s.organization_id = target_org_id
      and s.status = 'ACTIVE'
      and m.organization_id = target_org_id
      and m.profile_id = v_actor
      and m.status = 'ACTIVE'
    order by s.created_at
    limit 1;
  end if;

  if v_sales_intent_id is not null and not exists (
    select 1 from gestor.sales_intents si
    where si.id = v_sales_intent_id
      and si.organization_id = target_org_id
  ) then
    raise exception using errcode = '22023', message = 'Interesse de venda não encontrado nesta empresa.';
  end if;

  if v_proposal_id is not null and not exists (
    select 1 from gestor.proposals pr
    where pr.id = v_proposal_id
      and pr.organization_id = target_org_id
  ) then
    raise exception using errcode = '22023', message = 'Proposta não encontrada nesta empresa.';
  end if;

  order_number := gestor_private.next_number(target_org_id, 'ORDER');

  insert into gestor.orders (
    organization_id,
    proposal_id,
    sales_intent_id,
    household_id,
    seller_id,
    offer_id,
    number,
    status,
    correlation_id,
    source,
    pricing_snapshot,
    total_first_cycle_cents,
    recurring_total_cents
  ) values (
    target_org_id,
    v_proposal_id,
    v_sales_intent_id,
    v_household.id,
    v_seller_id,
    v_offer.id,
    order_number,
    'AWAITING_SIGNATURE',
    v_correlation_id,
    coalesce(nullif(input->>'source', ''), 'MANUAL'),
    input->'pricingSnapshot',
    (input->>'totalFirstCycleCents')::bigint,
    (input->>'recurringTotalCents')::bigint
  ) returning id into order_id;

  for item in select value from jsonb_array_elements(input->'items')
  loop
    v_version := null;
    v_product := null;
    v_rule := null;

    select * into v_version
    from gestor.product_versions pv
    where pv.id = nullif(item->>'productVersionId', '')::uuid
      and pv.organization_id = target_org_id;

    select * into v_product
    from gestor.products p
    where p.id = v_version.product_id
      and p.organization_id = target_org_id;

    select * into v_rule
    from gestor.pricing_rules pr
    where pr.id = nullif(item->>'pricingRuleId', '')::uuid
      and pr.organization_id = target_org_id
      and pr.product_version_id = v_version.id;

    if v_version.id is null
       or v_product.id is null
       or v_rule.id is null
       or (nullif(item->>'productId', '') is not null
           and v_product.id <> (item->>'productId')::uuid)
       or v_product.product_type is distinct from item->>'productCode'
       or not exists (
         select 1 from gestor.offer_items oi
         where oi.offer_id = v_offer.id
           and oi.organization_id = target_org_id
           and oi.product_version_id = v_version.id
           and oi.pricing_rule_id = v_rule.id
       ) then
      raise exception using errcode = '22023', message = 'Item não pertence à oferta desta empresa.';
    end if;

    if v_product.status <> 'ACTIVE'
       or v_version.status <> 'ACTIVE'
       or v_rule.status <> 'ACTIVE'
       or v_rule.effective_from > greatest(v_today, current_date)
       or (v_rule.effective_to is not null and v_rule.effective_to < least(v_today, current_date)) then
      raise exception using errcode = '22023', message = 'Produto ou preço inativo nesta empresa.';
    end if;

    -- Pessoas cobertas por este produto. Sem lista, vale a família inteira
    -- (compatível com quem chamava o comando antes desta versão).
    v_members := item->'members';
    if v_members is null or jsonb_typeof(v_members) = 'null' then
      select coalesce(jsonb_agg(
               jsonb_build_object('personId', hm.person_id)
               order by hm.is_primary desc, hm.joined_at, hm.person_id
             ), '[]'::jsonb)
      into v_members
      from gestor.household_members hm
      where hm.household_id = v_household.id
        and hm.left_at is null;
    end if;

    if jsonb_typeof(v_members) <> 'array' or jsonb_array_length(v_members) = 0 then
      raise exception using errcode = '22023', message = 'Cada produto precisa de ao menos uma pessoa coberta.';
    end if;
    if jsonb_array_length(v_members) > 50 then
      raise exception using errcode = '22023', message = 'Pessoas demais no mesmo produto.';
    end if;
    if (
      select count(distinct m.value->>'personId') from jsonb_array_elements(v_members) m
    ) <> jsonb_array_length(v_members) then
      raise exception using errcode = '22023', message = 'Pessoa repetida no mesmo produto.';
    end if;

    v_waiting_days := coalesce(v_version.waiting_period_days, 0);
    v_waiting_ends := v_today + v_waiting_days;

    v_coverage_snapshot := coalesce(item->'coverageSnapshot', '{}'::jsonb) || jsonb_build_object(
      'waitingPeriodDays', v_waiting_days,
      'waitingPeriodBasis', 'SALE_DATE',
      'waitingPeriodStartsAt', v_today,
      'waitingPeriodEndsAt', v_waiting_ends,
      'benefits', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'benefitCode', b.code::text,
          'name', b.name,
          'included', pvb.included,
          'waitingPeriodDays', coalesce(pvb.waiting_period_days, v_waiting_days),
          'waitingPeriodEndsAt', v_today + coalesce(pvb.waiting_period_days, v_waiting_days)
        ) order by b.code::text), '[]'::jsonb)
        from gestor.product_version_benefits pvb
        join gestor.benefits b on b.id = pvb.benefit_id and b.organization_id = target_org_id
        where pvb.product_version_id = v_version.id
          and v_product.product_type = 'FUNERAL'
      )
    );

    insert into gestor.order_items (
      organization_id,
      order_id,
      product_id,
      product_version_id,
      pricing_rule_id,
      product_code,
      status,
      pricing_snapshot,
      first_cycle_cents,
      recurring_cents
    ) values (
      target_org_id,
      order_id,
      v_product.id,
      v_version.id,
      v_rule.id,
      v_product.product_type,
      'PENDING',
      item->'pricingSnapshot',
      (item->>'firstCycleCents')::bigint,
      (item->>'recurringCents')::bigint
    ) returning id into order_item_id;

    contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
    product_snapshot := jsonb_build_object(
      'productId', v_product.id,
      'productVersionId', v_version.id,
      'pricingRuleId', v_rule.id,
      'productCode', v_product.product_type
    );

    insert into gestor.contracts (
      organization_id,
      order_id,
      order_item_id,
      household_id,
      number,
      contract_type,
      status,
      template_snapshot,
      product_snapshot,
      pricing_snapshot,
      coverage_snapshot
    ) values (
      target_org_id,
      order_id,
      order_item_id,
      v_household.id,
      contract_number,
      v_product.product_type,
      'AWAITING_SIGNATURE',
      jsonb_build_object('pendingLegalTemplate', true),
      product_snapshot,
      item->'pricingSnapshot',
      v_coverage_snapshot
    ) returning id into contract_id;

    insert into gestor.subscriptions (
      organization_id,
      order_item_id,
      contract_id,
      household_id,
      product_id,
      product_version_id,
      product_code,
      status,
      waiting_period_ends_at,
      billing_day,
      recurring_amount_cents,
      snapshot
    ) values (
      target_org_id,
      order_item_id,
      contract_id,
      v_household.id,
      v_product.id,
      v_version.id,
      v_product.product_type,
      'PENDING_SIGNATURE',
      v_waiting_ends,
      v_billing_day,
      (item->>'recurringCents')::bigint,
      product_snapshot || jsonb_build_object(
        'pricing', item->'pricingSnapshot',
        'waitingPeriod', jsonb_build_object(
          'days', v_waiting_days,
          'basis', 'SALE_DATE',
          'startsAt', v_today,
          'endsAt', v_waiting_ends
        )
      )
    ) returning id into subscription_id;

    -- Titular da família assina o contrato.
    if v_household.primary_person_id is not null then
      insert into gestor.contract_parties (
        organization_id, contract_id, person_id, role, relationship, billable
      ) values (
        target_org_id, contract_id, v_household.primary_person_id,
        'CONTRACTING_PARTY', 'TITULAR', false
      );
    end if;

    v_member_count := 0;
    for v_member in select value from jsonb_array_elements(v_members)
    loop
      v_person_id := nullif(v_member->>'personId', '')::uuid;
      v_household_member := null;

      select * into v_household_member
      from gestor.household_members hm
      where hm.household_id = v_household.id
        and hm.person_id = v_person_id
        and hm.left_at is null;

      if v_household_member.person_id is null or not exists (
        select 1 from gestor.people p
        where p.id = v_person_id
          and p.organization_id = target_org_id
          and p.status = 'ACTIVE'
      ) then
        raise exception using errcode = '22023', message = 'Pessoa não pertence a esta família.';
      end if;

      v_member_role := case
        when v_household_member.is_primary or v_person_id = v_household.primary_person_id
          then 'PRIMARY_HOLDER'
        else 'DEPENDENT'
      end;
      v_member_billable := coalesce((v_member->>'billable')::boolean, true);

      insert into gestor.subscription_members (
        organization_id,
        subscription_id,
        person_id,
        role,
        relationship,
        billable,
        status,
        waiting_period_ends_at
      ) values (
        target_org_id,
        subscription_id,
        v_person_id,
        v_member_role,
        v_household_member.relationship,
        v_member_billable,
        'PENDING',
        v_waiting_ends
      );

      insert into gestor.contract_parties (
        organization_id,
        contract_id,
        person_id,
        role,
        relationship,
        billable,
        waiting_period_starts_at,
        waiting_period_ends_at
      ) values (
        target_org_id,
        contract_id,
        v_person_id,
        case when v_product.product_type = 'TELEMEDICINE' then 'TELEMEDICINE_BENEFICIARY' else v_member_role end,
        v_household_member.relationship,
        v_member_billable,
        v_today,
        v_waiting_ends
      );

      v_member_count := v_member_count + 1;
    end loop;

    -- Carência por cobertura (benefício) do plano funerário.
    if v_product.product_type = 'FUNERAL' then
      insert into gestor.funeral_coverages (
        organization_id,
        subscription_id,
        benefit_id,
        included,
        limits_snapshot,
        waiting_period_ends_at,
        provider_reference,
        status
      )
      select
        target_org_id,
        subscription_id,
        pvb.benefit_id,
        pvb.included,
        pvb.limits,
        v_today + coalesce(pvb.waiting_period_days, v_waiting_days),
        b.provider_reference,
        'ACTIVE'
      from gestor.product_version_benefits pvb
      join gestor.benefits b on b.id = pvb.benefit_id and b.organization_id = target_org_id
      where pvb.product_version_id = v_version.id;
    end if;

    contract_ids := contract_ids || jsonb_build_array(contract_id);
    subscription_ids := subscription_ids || jsonb_build_array(subscription_id);
    v_subscriptions := v_subscriptions || jsonb_build_array(jsonb_build_object(
      'id', subscription_id,
      'contractId', contract_id,
      'contractNumber', contract_number,
      'productCode', v_product.product_type,
      'waitingPeriodDays', v_waiting_days,
      'waitingPeriodEndsAt', v_waiting_ends,
      'members', v_member_count
    ));
  end loop;

  if v_sales_intent_id is not null then
    update gestor.sales_intents
    set status = 'CONVERTED'
    where id = v_sales_intent_id
      and sales_intents.organization_id = target_org_id;
  end if;

  update gestor.customer_accounts ca
  set contract_status = 'PENDING_SIGNATURE',
      updated_at = timezone('utc', now())
  where ca.organization_id = target_org_id
    and ca.household_id = v_household.id
    and ca.contract_status = 'NOT_CONTRACTED';

  v_result := jsonb_build_object(
    'id', order_id,
    'number', order_number,
    'status', 'AWAITING_SIGNATURE',
    'organizationId', target_org_id,
    'householdId', v_household.id,
    'sellerId', v_seller_id,
    'contractIds', contract_ids,
    'subscriptionIds', subscription_ids,
    'subscriptions', v_subscriptions,
    'correlationId', v_correlation_id,
    'duplicate', false
  );

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, new_data, metadata
  ) values (
    target_org_id,
    coalesce(v_actor, auth.uid()),
    nullif(input->>'requestId', ''),
    'PLAN_SALE',
    'orders',
    order_id::text,
    'INSERT',
    jsonb_build_object(
      'number', order_number,
      'householdId', v_household.id,
      'offerId', v_offer.id,
      'sellerId', v_seller_id,
      'billingDay', v_billing_day,
      'totalFirstCycleCents', input->>'totalFirstCycleCents',
      'recurringTotalCents', input->>'recurringTotalCents'
    ),
    jsonb_build_object('subscriptions', v_subscriptions)
  );

  if v_idempotency_key is not null then
    insert into gestor.idempotency_keys (
      organization_id, scope, idempotency_key, request_hash, response_status, response_body
    ) values (
      target_org_id, v_idempotency_scope, v_idempotency_key, v_request_hash, 200, v_result
    );
  end if;

  return v_result;
end;
$$;

revoke all on function gestor.command_create_order(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_create_order(jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Primeira cobrança sem regra de divisão
-- ---------------------------------------------------------------------------
-- Igual à 0009, exceto: alocação de produto sem nenhuma regra de divisão ativa
-- é ignorada (fica em splitAllocationsSkipped) em vez de bloquear a cobrança.
create or replace function gestor.command_create_billing(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  order_id uuid := (input->>'orderId')::uuid;
  invoice_id uuid;
  invoice_number text;
  charge_id uuid;
  line jsonb;
  allocation jsonb;
  order_item_id uuid;
  invoice_item_id uuid;
  split_rule_id uuid;
  line_type text;
  quote jsonb := input->'quote';
  skipped_allocations jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'finance.write') then
    raise exception 'Finance permission required';
  end if;

  invoice_number := gestor_private.next_number(target_org_id, 'INVOICE');

  insert into gestor.invoices (
    organization_id,
    household_id,
    order_id,
    number,
    status,
    issue_date,
    due_date,
    subtotal_cents,
    discount_cents,
    total_cents
  ) values (
    target_org_id,
    (input->>'householdId')::uuid,
    order_id,
    invoice_number,
    'OPEN',
    current_date,
    (input->>'dueDate')::date,
    (quote->>'grandFirstCycleCents')::bigint,
    abs(least((quote->>'discountTotalCents')::bigint, 0)),
    (quote->>'grandFirstCycleCents')::bigint
  ) returning id into invoice_id;

  for line in select value from jsonb_array_elements(quote->'lines')
  loop
    select oi.id into order_item_id
    from gestor.order_items oi
    where oi.order_id = order_id
      and oi.product_code = line->>'productCode'
    order by oi.created_at
    limit 1;

    line_type := case
      when upper(line->>'componentCode') like '%ADHESION%' then 'ADHESION'
      when upper(line->>'componentCode') like '%MAINTENANCE%' then 'MAINTENANCE'
      when line->>'productCode' = 'TELEMEDICINE' then 'TELEMEDICINE'
      when line->>'cadence' = 'DISCOUNT' then 'DISCOUNT'
      when line->>'cadence' = 'INSTALLMENT' then 'INSTALLMENT'
      else 'ADDON'
    end;

    insert into gestor.invoice_items (
      organization_id,
      invoice_id,
      order_item_id,
      subscription_id,
      product_code,
      line_type,
      description,
      quantity,
      unit_amount_cents,
      total_amount_cents,
      pricing_snapshot
    ) values (
      target_org_id,
      invoice_id,
      order_item_id,
      (select s.id from gestor.subscriptions s where s.order_item_id = order_item_id),
      line->>'productCode',
      line_type,
      coalesce(line->>'label', line->>'componentCode'),
      (line->>'quantity')::integer,
      (line->>'unitAmountCents')::bigint,
      case
        when line->>'cadence' = 'INSTALLMENT'
          then (line->>'totalAmountCents')::bigint / greatest((line->>'installments')::integer, 1)
        else (line->>'totalAmountCents')::bigint
      end,
      line
    );
  end loop;

  insert into gestor.charges (
    organization_id,
    invoice_id,
    provider,
    idempotency_key,
    method,
    status,
    amount_cents,
    due_date
  ) values (
    target_org_id,
    invoice_id,
    'MANUAL',
    input->>'idempotencyKey',
    input->>'method',
    'CREATED',
    (quote->>'grandFirstCycleCents')::bigint,
    (input->>'dueDate')::date
  ) returning id into charge_id;

  for allocation in select value from jsonb_array_elements(coalesce(input->'allocations', '[]'::jsonb))
  loop
    split_rule_id := null;

    select sr.id into split_rule_id
    from gestor.split_rules sr
    where sr.organization_id = target_org_id
      and sr.product_code = allocation->>'productCode'
      and sr.version = (allocation->>'ruleVersion')::integer
      and sr.status = 'ACTIVE'
      and sr.effective_from <= current_date
      and (sr.effective_to is null or sr.effective_to >= current_date)
    order by sr.effective_from desc
    limit 1;

    if split_rule_id is null then
      -- Com regra ativa para o produto, versão diferente continua sendo erro.
      if exists (
        select 1 from gestor.split_rules sr
        where sr.organization_id = target_org_id
          and sr.product_code = allocation->>'productCode'
          and sr.status = 'ACTIVE'
          and sr.effective_from <= current_date
          and (sr.effective_to is null or sr.effective_to >= current_date)
      ) then
        raise exception 'Active split rule not found for product % version %',
          allocation->>'productCode', allocation->>'ruleVersion';
      end if;

      -- Sem nenhuma regra ativa: cobrança sem divisão automática.
      skipped_allocations := skipped_allocations || jsonb_build_array(jsonb_build_object(
        'productCode', allocation->>'productCode',
        'recipientCode', allocation->>'recipientCode',
        'amountCents', allocation->>'amountCents',
        'reason', 'NO_ACTIVE_SPLIT_RULE'
      ));
      continue;
    end if;

    select ii.id into invoice_item_id
    from gestor.invoice_items ii
    where ii.invoice_id = invoice_id
      and ii.product_code = allocation->>'productCode'
    order by ii.created_at
    limit 1;

    insert into gestor.charge_split_allocations (
      organization_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      split_rule_version,
      product_code,
      recipient_code,
      amount_cents,
      status
    ) values (
      target_org_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      (allocation->>'ruleVersion')::integer,
      allocation->>'productCode',
      allocation->>'recipientCode',
      (allocation->>'amountCents')::bigint,
      'EXPECTED'
    );
  end loop;

  update gestor.orders set status = 'AWAITING_PAYMENT' where id = order_id;
  update gestor.contracts
  set status = case when status = 'SIGNED' then 'AWAITING_FIRST_PAYMENT' else status end
  where gestor.contracts.order_id = order_id;

  return jsonb_build_object(
    'invoiceId', invoice_id,
    'chargeId', charge_id,
    'chargeAmountCents', quote->>'grandFirstCycleCents',
    'idempotencyKey', input->>'idempotencyKey',
    'splitAllocationsSkipped', skipped_allocations
  );
end;
$$;

-- Permissões iguais às da 202610170005.
revoke all on function gestor.command_create_billing(jsonb) from public, anon;
grant execute on function gestor.command_create_billing(jsonb) to authenticated, service_role;

commit;

reset search_path;
