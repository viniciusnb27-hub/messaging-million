-- Seed da homologação EVA, parte 50: MobiPedidos (delivery / restaurante).
--
-- Parte opcional: depende do port do MobiPedidos (PR #641, schemas pedidos e
-- pedidos_private). Se ele ainda não está neste banco, só avisa e sai. Os
-- planos dependem do kit de produto (PR #626); sem ele, só essa parte é pulada.
--
-- Usa as empresas clientes criadas na parte 40:
--   hid(1, 3) Pizzaria Bella Teste   -> plano FREE     -> dono: Lia Lojista hid(2, 10)
--   hid(1, 4) Hamburgueria Exemplo   -> plano COMPLETO -> dono: hid(2, 851)
--   hid(1, 5) Sushi Demo             -> plano IA       -> dono: hid(2, 852)
--
-- A loja nasce pelo comando real de provisionamento
-- (pedidos.mobipedidos_apply_eva_provision), o mesmo que a EVA chama. Ele é
-- idempotente pelo request_id fixo: na segunda rodada devolve o recibo gravado.
-- O cardápio é publicado por pedidos.mobipedidos_publish_menu (como serviço).
--
-- Pedidos entram direto nas tabelas, com histórico e ticket de cozinha
-- coerentes com o status, marcados is_test = true. Não usamos os comandos de
-- checkout/transição porque eles gravam eventos em pedidos_private.outbox_events
-- (inclusive o evento faturável); aqui nenhum evento de outbox é criado.
--
-- Ids fixos desta parte:
--   hid(2, 851..852) donos fictícios das lojas 2 e 3
--   hid(62, n) subscription_id fictício, hid(63, n) request_id do provisionamento
--   hid(71, r*100+k) clientes, hid(72, r*100+k) pedidos, hid(73, ...) itens
-- Rastreio público do pedido: token = rpad('homolog-' || id do pedido sem
-- hífens, 43, '0'); serve em pedidos.mobipedidos_track_order.

do $mobipedidos$
declare
  v_pedidos_product uuid;
  v_loja record;
  v_receipt jsonb;
  v_registry boolean := to_regclass('private.eva_product_tenants') is not null;
  v_plans boolean := to_regclass('public.eva_product_plans') is not null;
  v_limits jsonb;
  v_plan_approved boolean;
begin
  if to_regclass('pedidos.restaurants') is null
     or to_regprocedure('pedidos.mobipedidos_apply_eva_provision(jsonb)') is null then
    raise notice 'PULADO 50_mobipedidos: port do MobiPedidos (#641, schema pedidos) ainda não está neste banco';
    return;
  end if;

  -- Volta para o papel de serviço sem usuário (partes anteriores trocam o sub).
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

  select id into v_pedidos_product from public.eva_products where code = 'MOBIPEDIDOS';

  -- Planos FREE / COMPLETO / IA. A migration do kit (#626) já cadastra os três
  -- em rascunho, com adesão "a definir"; aqui só completa se faltar algum, com
  -- os mesmos valores, e nunca altera o que existe.
  if not v_plans then
    raise notice 'PULADO 50_mobipedidos (planos): kit de produto (#626, eva_product_plans) ainda não está neste banco';
  elsif v_pedidos_product is null then
    raise notice 'PULADO 50_mobipedidos (planos): produto MOBIPEDIDOS ausente em eva_products';
  else
    insert into public.eva_product_plans (
      product_id, code, name, description, status, billing_interval,
      price_cents, setup_fee_cents, fidelity_months, early_termination_fee_cents, sort_order, metadata
    )
    select v_pedidos_product, s.code, s.name, s.description, 'draft', 'monthly',
      s.price_cents, null, 0, null, s.sort_order, s.metadata
    from (values
      ('FREE', 'Free', 'Todos os recursos do Completo, com limite de pedidos por mês.', 0::bigint, 10,
       '{"limits":{"orders_per_month":50},"featureFlags":{"whatsapp_ai_orders":false}}'::jsonb),
      ('COMPLETO', 'Completo', 'Cardápio, loja online, pedidos, cozinha, caixa/PDV, entregas e equipe, sem limite de pedidos.', 9990::bigint, 20,
       '{"limits":{"orders_per_month":null},"featureFlags":{"whatsapp_ai_orders":false}}'::jsonb),
      ('IA', 'IA', 'Tudo do Completo e uma IA que responde e atende pedidos pelo WhatsApp (em breve).', 19900::bigint, 30,
       '{"limits":{"orders_per_month":null},"featureFlags":{"whatsapp_ai_orders":false}}'::jsonb)
    ) as s(code, name, description, price_cents, sort_order, metadata)
    on conflict (product_id, code) do nothing;
  end if;

  -- Donos fictícios das lojas 2 e 3 (a loja 1 é da Lia Lojista, parte 10).
  perform pg_temp.usuario(pg_temp.hid(2, 851), 'lojista.hamburgueria@eva-homolog.test', 'Hugo Hamburgueiro (teste)', pg_temp.fone(851));
  perform pg_temp.usuario(pg_temp.hid(2, 852), 'lojista.sushi@eva-homolog.test', 'Sara Sushiman (teste)', pg_temp.fone(852));
  insert into public.user_roles (user_id, role) values
    (pg_temp.hid(2, 851), 'user'),
    (pg_temp.hid(2, 852), 'user')
  on conflict (user_id, role) do nothing;
  insert into public.eva_identity_profiles (user_id, display_name, email, eva_role, status, identity_source)
  select p.id, p.name, p.email, 'operator', 'active', 'homolog-seed'
  from public.profiles p
  where p.id in (pg_temp.hid(2, 851), pg_temp.hid(2, 852))
  on conflict (user_id) do update set display_name = excluded.display_name, email = excluded.email;
  insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
    (pg_temp.hid(1, 4), pg_temp.hid(2, 851), 'admin', '{}', true),
    (pg_temp.hid(1, 5), pg_temp.hid(2, 852), 'admin', '{}', true)
  on conflict (empresa_id, user_id) do update set active = true;

  for v_loja in
    select * from (values
      (3, 'Pizzaria Bella Teste', 'Pizzaria Bella Teste Ltda (fictícia)', 'homolog-pizzaria-bella', pg_temp.hid(2, 10),
       'Lia Lojista (teste)', 'lojista@eva-homolog.test', 'FREE'),
      (4, 'Hamburgueria Exemplo', 'Hamburgueria Exemplo Ltda (fictícia)', 'homolog-hamburgueria-exemplo', pg_temp.hid(2, 851),
       'Hugo Hamburgueiro (teste)', 'lojista.hamburgueria@eva-homolog.test', 'COMPLETO'),
      (5, 'Sushi Demo', 'Sushi Demo Ltda (fictícia)', 'homolog-sushi-demo', pg_temp.hid(2, 852),
       'Sara Sushiman (teste)', 'lojista.sushi@eva-homolog.test', 'IA')
    ) as l(n, nome, razao, slug, dono, dono_nome, dono_email, plano)
  loop
    -- Provisionamento pelo comando real. offer_code é o único aceito hoje
    -- pelo comando; o plano do kit fica registrado nos metadados abaixo.
    v_receipt := pedidos.mobipedidos_apply_eva_provision(jsonb_build_object(
      'request_id', pg_temp.hid(63, v_loja.n)::text,
      'idempotency_key', 'homolog-seed-mobipedidos-' || v_loja.n,
      'customer_id', pg_temp.hid(1, v_loja.n)::text,
      'customer_unit_id', pg_temp.hid(60, v_loja.n)::text,
      'subscription_id', pg_temp.hid(62, v_loja.n)::text,
      'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
      'action', 'provision',
      'display_name', v_loja.nome,
      'legal_name', v_loja.razao,
      'cnpj', pg_temp.cnpj(800 + v_loja.n),
      'slug', v_loja.slug,
      'admin', jsonb_build_object('eva_user_id', v_loja.dono::text, 'name', v_loja.dono_nome, 'email', v_loja.dono_email)
    ));

    -- Plano do kit na instalação e nos limites da loja (FREE: 50 pedidos/mês).
    v_limits := null;
    if v_plans then
      select pl.metadata -> 'limits' into v_limits
      from public.eva_product_plans pl
      where pl.product_id = v_pedidos_product and pl.code = v_loja.plano;
    end if;

    update pedidos.eva_installations i
    set metadata = i.metadata || jsonb_build_object('plan_code', v_loja.plano, 'homologSeed', true)
    where i.restaurant_id = (v_receipt ->> 'restaurant_id')::uuid
      and i.metadata ->> 'plan_code' is distinct from v_loja.plano;

    -- Com o plano aprovado no catálogo, troca pelo comando real (só se mudou);
    -- sem ele, grava só os limites.
    -- (SQL dinâmico: o catálogo pode não existir neste banco.)
    v_plan_approved := false;
    if v_plans and to_regprocedure('pedidos.mobipedidos_apply_plan(uuid,text)') is not null then
      execute 'select exists (select 1 from public.eva_product_plans pl
                 where pl.product_id = $1 and pl.code = $2 and pl.status = ''approved'')'
        into v_plan_approved using v_pedidos_product, v_loja.plano;
    end if;
    if v_plan_approved then
      if (select e.capabilities ->> 'plan_code' from pedidos.entitlement_cache e
          where e.restaurant_id = (v_receipt ->> 'restaurant_id')::uuid) is distinct from v_loja.plano then
        execute 'select pedidos.mobipedidos_apply_plan($1, $2)' using (v_receipt ->> 'restaurant_id')::uuid, v_loja.plano;
      end if;
    else
      update pedidos.entitlement_cache e
      set limits = v_limits
      where v_limits is not null
        and e.restaurant_id = (v_receipt ->> 'restaurant_id')::uuid
        and e.limits is distinct from v_limits;
    end if;

    update pedidos.store_settings s
    set delivery_fee_cents = 700, min_order_cents = 2500, avg_preparation_minutes = 35
    where s.restaurant_id = (v_receipt ->> 'restaurant_id')::uuid
      and (s.delivery_fee_cents, s.min_order_cents) is distinct from (700::bigint, 2500::bigint);

    -- Liga a instância do registro central (parte 40) à loja do MobiPedidos.
    if v_registry then
      update private.eva_product_tenants t
      set external_kind = 'pedidos_tenant',
          external_ref = v_receipt ->> 'tenant_id',
          metadata = t.metadata || jsonb_build_object(
            'planCode', v_loja.plano,
            'pedidosRestaurantId', v_receipt ->> 'restaurant_id',
            'pedidosStoreSlug', v_receipt ->> 'store_slug')
      where t.id = pg_temp.hid(60, v_loja.n)
        and t.external_ref is distinct from v_receipt ->> 'tenant_id';
    end if;
  end loop;
end
$mobipedidos$;

-- Cardápios: um por loja, publicado uma única vez (se a loja já tem cardápio
-- publicado, não publica de novo).
do $mobipedidos_cardapio$
declare
  v_loja record;
  v_restaurant uuid;
begin
  if to_regclass('pedidos.restaurants') is null
     or to_regprocedure('pedidos.mobipedidos_publish_menu(uuid,jsonb)') is null then
    raise notice 'PULADO 50_mobipedidos (cardápio): port do MobiPedidos ausente';
    return;
  end if;

  for v_loja in
    select * from (values
      (3, '{"name":"Cardápio Pizzaria Bella (exemplo)","categories":[
        {"name":"Pizzas salgadas","description":"Massa fina, forno a lenha (exemplo).","products":[
          {"name":"Pizza Margherita (teste)","description":"Molho de tomate, muçarela e manjericão.","price_cents":4990},
          {"name":"Pizza Calabresa (teste)","description":"Calabresa fatiada e cebola.","price_cents":5290},
          {"name":"Pizza Quatro Queijos (teste)","description":"Muçarela, provolone, parmesão e gorgonzola.","price_cents":5890}]},
        {"name":"Pizzas doces","products":[
          {"name":"Pizza Chocolate com Morango (teste)","price_cents":4590}]},
        {"name":"Bebidas","products":[
          {"name":"Refrigerante lata (exemplo)","price_cents":700},
          {"name":"Suco natural 500 ml (exemplo)","price_cents":1100},
          {"name":"Água sem gás (exemplo)","price_cents":450,"available":false}]}]}'::jsonb),
      (4, '{"name":"Cardápio Hamburgueria Exemplo","categories":[
        {"name":"Hambúrgueres","description":"Blend 160 g (exemplo).","products":[
          {"name":"X-Burger (teste)","description":"Pão, carne, queijo.","price_cents":2890},
          {"name":"X-Bacon (teste)","description":"Pão, carne, queijo e bacon.","price_cents":3290},
          {"name":"Smash Duplo (teste)","description":"Dois smash, cheddar e cebola caramelizada.","price_cents":3690},
          {"name":"Veggie Burger (teste)","description":"Hambúrguer de grão-de-bico.","price_cents":3190}]},
        {"name":"Acompanhamentos","products":[
          {"name":"Batata frita (exemplo)","price_cents":1490},
          {"name":"Onion rings (exemplo)","price_cents":1690}]},
        {"name":"Bebidas","products":[
          {"name":"Milkshake 400 ml (exemplo)","price_cents":1890}]}]}'::jsonb),
      (5, '{"name":"Cardápio Sushi Demo","categories":[
        {"name":"Combinados","products":[
          {"name":"Combinado 20 peças (teste)","description":"Sushis e sashimis variados.","price_cents":7990},
          {"name":"Combinado 40 peças (teste)","price_cents":13990}]},
        {"name":"Temakis","products":[
          {"name":"Temaki salmão (teste)","price_cents":3290},
          {"name":"Temaki skin (teste)","price_cents":2690}]},
        {"name":"Quentes","products":[
          {"name":"Hot roll 10 peças (teste)","price_cents":3490},
          {"name":"Yakisoba (teste)","price_cents":4290}]},
        {"name":"Bebidas","products":[
          {"name":"Chá verde gelado (exemplo)","price_cents":900}]}]}'::jsonb)
    ) as l(n, menu)
  loop
    select i.restaurant_id into v_restaurant
    from pedidos.eva_installations i
    where i.eva_customer_id = pg_temp.hid(1, v_loja.n)::text
      and i.eva_unit_id = pg_temp.hid(60, v_loja.n)::text;
    if v_restaurant is null then
      raise exception 'SEED_50: loja % não foi provisionada', v_loja.n;
    end if;
    if not exists (
      select 1 from pedidos.menu_versions mv
      where mv.restaurant_id = v_restaurant and mv.status = 'published'
    ) then
      perform pedidos.mobipedidos_publish_menu(v_restaurant, v_loja.menu);
    end if;
  end loop;
end
$mobipedidos_cardapio$;

-- Clientes e pedidos fictícios. Cada pedido entra com histórico de status
-- (new -> ... -> status final) e ticket de cozinha no estágio coerente.
-- Nada vai para a outbox; is_test = true para nunca contar como faturável.
do $mobipedidos_pedidos$
declare
  v_ped record;
  v_restaurant uuid;
  v_tenant uuid;
  v_menu_version uuid;
  v_order_id uuid;
  v_customer_id uuid;
  v_subtotal bigint;
  v_fee bigint;
  v_inserted integer;
  v_item record;
  v_k integer;
  v_path text[];  -- texto: o tipo pedidos.* não existe quando a parte é pulada
  v_stage text;
  v_dono uuid;
  v_created timestamptz;
begin
  if to_regclass('pedidos.orders') is null then
    raise notice 'PULADO 50_mobipedidos (pedidos): port do MobiPedidos ausente';
    return;
  end if;

  for v_ped in
    select * from (values
      -- loja, seq, cliente, tipo, pagamento, status final, minutos atrás, itens (nome do produto x qtd)
      (3, 1, 'Ana Cliente (teste)', 'delivery', 'pix', 'new', 5,
       '[["Pizza Margherita (teste)",1],["Refrigerante lata (exemplo)",2]]'),
      (3, 2, 'Bruno Cliente (teste)', 'pickup', 'cash', 'preparing', 25,
       '[["Pizza Calabresa (teste)",1]]'),
      (3, 3, 'Carla Cliente (teste)', 'delivery', 'credit_card', 'completed', 1440,
       '[["Pizza Quatro Queijos (teste)",1],["Pizza Chocolate com Morango (teste)",1]]'),
      (3, 4, 'Ana Cliente (teste)', 'delivery', 'pix', 'cancelled', 2880,
       '[["Pizza Calabresa (teste)",2]]'),
      (4, 1, 'Diego Cliente (teste)', 'delivery', 'debit_card', 'new', 3,
       '[["X-Bacon (teste)",2],["Batata frita (exemplo)",1]]'),
      (4, 2, 'Elisa Cliente (teste)', 'delivery', 'pix', 'out_for_delivery', 40,
       '[["Smash Duplo (teste)",1],["Milkshake 400 ml (exemplo)",1]]'),
      (4, 3, 'Fábio Cliente (teste)', 'pickup', 'cash', 'ready', 30,
       '[["Veggie Burger (teste)",1],["Onion rings (exemplo)",1]]'),
      (4, 4, 'Diego Cliente (teste)', 'delivery', 'credit_card', 'completed', 1500,
       '[["X-Burger (teste)",3]]'),
      (5, 1, 'Gabi Cliente (teste)', 'delivery', 'pix', 'confirmed', 10,
       '[["Combinado 20 peças (teste)",1],["Chá verde gelado (exemplo)",2]]'),
      (5, 2, 'Heitor Cliente (teste)', 'pickup', 'credit_card', 'completed', 3000,
       '[["Temaki salmão (teste)",2],["Hot roll 10 peças (teste)",1]]'),
      (5, 3, 'Gabi Cliente (teste)', 'delivery', 'cash', 'cancelled', 4320,
       '[["Yakisoba (teste)",1]]')
    ) as p(loja, seq, cliente, tipo, pagamento, status, minutos, itens)
  loop
    select i.restaurant_id, i.tenant_id into v_restaurant, v_tenant
    from pedidos.eva_installations i
    where i.eva_customer_id = pg_temp.hid(1, v_ped.loja)::text
      and i.eva_unit_id = pg_temp.hid(60, v_ped.loja)::text;
    select mv.id into v_menu_version
    from pedidos.menu_versions mv
    where mv.restaurant_id = v_restaurant and mv.status = 'published'
    order by mv.version desc limit 1;
    if v_restaurant is null or v_menu_version is null then
      raise exception 'SEED_50: loja % sem instalação ou cardápio publicado', v_ped.loja;
    end if;

    v_dono := case v_ped.loja when 3 then pg_temp.hid(2, 10) when 4 then pg_temp.hid(2, 851) else pg_temp.hid(2, 852) end;
    v_order_id := pg_temp.hid(72, v_ped.loja * 100 + v_ped.seq);
    v_created := now() - make_interval(mins => v_ped.minutos);

    -- Cliente: um por nome e loja (id derivado do primeiro pedido dele).
    v_customer_id := pg_temp.hid(71, v_ped.loja * 100 + (
      select min(x.seq) from (values
        (3, 1, 'Ana Cliente (teste)'), (3, 2, 'Bruno Cliente (teste)'), (3, 3, 'Carla Cliente (teste)'),
        (4, 1, 'Diego Cliente (teste)'), (4, 2, 'Elisa Cliente (teste)'), (4, 3, 'Fábio Cliente (teste)'),
        (5, 1, 'Gabi Cliente (teste)'), (5, 2, 'Heitor Cliente (teste)')
      ) as x(loja, seq, nome) where x.loja = v_ped.loja and x.nome = v_ped.cliente));
    insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
    values (v_customer_id, v_tenant, v_restaurant, v_ped.cliente,
            right(pg_temp.fone(900 + v_ped.loja * 10 + v_ped.seq), 4))
    on conflict (id) do nothing;

    -- Total a partir dos preços publicados do cardápio.
    select coalesce(sum(pr.price_cents * (it.value ->> 1)::integer), 0) into v_subtotal
    from jsonb_array_elements(v_ped.itens::jsonb) it
    join pedidos.products pr on pr.menu_version_id = v_menu_version and pr.name = it.value ->> 0;
    v_fee := case when v_ped.tipo = 'delivery' then 700 else 0 end;

    -- Caminho de status até o final, como os comandos de transição gravariam
    -- (a versão do pedido sobe 1 por transição).
    v_path := case v_ped.status
      when 'new' then array['new']
      when 'confirmed' then array['new', 'confirmed']
      when 'preparing' then array['new', 'confirmed', 'preparing']
      when 'ready' then array['new', 'confirmed', 'preparing', 'ready']
      when 'out_for_delivery' then array['new', 'confirmed', 'preparing', 'ready', 'out_for_delivery']
      when 'completed' then case when v_ped.tipo = 'delivery'
        then array['new', 'confirmed', 'preparing', 'ready', 'out_for_delivery', 'completed']
        else array['new', 'confirmed', 'preparing', 'ready', 'completed'] end
      when 'cancelled' then array['new', 'cancelled']
    end;

    insert into pedidos.orders (
      id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
      order_number, status, order_type, payment_method, payment_status, version,
      subtotal_cents, delivery_fee_cents, discount_cents, total_cents,
      customer_display_name, delivery_address, notes, is_test, estimated_minutes, created_at, updated_at
    ) values (
      v_order_id, v_tenant, v_restaurant, v_menu_version, v_customer_id,
      pedidos_private.mobipedidos_sha256(rpad('homolog-' || replace(v_order_id::text, '-', ''), 43, '0')),
      lpad(v_ped.seq::text, 4, '0'), v_ped.status::pedidos.order_status, v_ped.tipo::pedidos.order_type,
      v_ped.pagamento::pedidos.payment_method,
      case when v_ped.status = 'completed' then 'paid' else 'pending' end::pedidos.payment_status,
      cardinality(v_path), v_subtotal, v_fee, 0, v_subtotal + v_fee,
      v_ped.cliente,
      case when v_ped.tipo = 'delivery' then jsonb_build_object(
        'postal_code', '80000' || lpad((100 + v_ped.seq)::text, 3, '0'),
        'street', 'Rua Exemplo de Teste', 'number', (10 * v_ped.seq)::text, 'complement', null,
        'neighborhood', 'Bairro Fictício', 'city', 'Curitiba', 'state', 'PR') end,
      'Pedido fictício da homologação', true, 35, v_created, v_created
    ) on conflict (id) do nothing;
    get diagnostics v_inserted = row_count;
    continue when v_inserted = 0;

    v_k := 0;
    for v_item in
      select pr.id as product_id, pr.name, pr.price_cents, (it.value ->> 1)::integer as qtd
      from jsonb_array_elements(v_ped.itens::jsonb) with ordinality it(value, ord)
      join pedidos.products pr on pr.menu_version_id = v_menu_version and pr.name = it.value ->> 0
      order by it.ord
    loop
      v_k := v_k + 1;
      insert into pedidos.order_items (
        id, tenant_id, restaurant_id, order_id, product_id, product_name,
        quantity, unit_price_cents, total_price_cents
      ) values (
        pg_temp.hid(73, (v_ped.loja * 100 + v_ped.seq) * 10 + v_k), v_tenant, v_restaurant, v_order_id,
        v_item.product_id, v_item.name, v_item.qtd, v_item.price_cents, v_item.qtd * v_item.price_cents
      );
    end loop;

    insert into pedidos.order_status_history (
      tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, reason_code, occurred_at, metadata
    )
    select v_tenant, v_restaurant, v_order_id,
      case when s.ord > 1 then v_path[s.ord - 1] end::pedidos.order_status, s.st::pedidos.order_status,
      case when s.ord > 1 then v_dono end,
      case when s.st = 'cancelled' then 'merchant_unavailable' end,
      v_created + make_interval(mins => (s.ord - 1)::integer * 5),
      jsonb_build_object('source', 'homolog_seed', 'test', true)
    from unnest(v_path) with ordinality as s(st, ord);

    v_stage := case v_ped.status
      when 'new' then 'new' when 'confirmed' then 'new'
      when 'preparing' then 'preparing' when 'ready' then 'ready'
      when 'cancelled' then 'cancelled' else 'completed'
    end;
    insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage, created_at)
    values (v_tenant, v_restaurant, v_order_id, v_stage::pedidos.ticket_stage, v_created);

    -- Numeração da loja continua depois dos pedidos fictícios.
    insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
    values (v_restaurant, v_ped.seq)
    on conflict (restaurant_id) do update
      set last_number = greatest(c.last_number, excluded.last_number), updated_at = now();
  end loop;
end
$mobipedidos_pedidos$;
