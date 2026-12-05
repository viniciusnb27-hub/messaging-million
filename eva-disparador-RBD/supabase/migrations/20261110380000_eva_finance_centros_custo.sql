-- dono: Ederson (Diretoria liga e desliga eva.finance_cost_centers por empresa)
-- Centros de custo por negócio: lucro e custo de cada um (Telemedicina, MobiPedidos, FreeMobi,
-- GestorFlow e Corporativo/Infra compartilhada).
--
-- * eva_finance_cost_center_setup_defaults: a Diretoria cria os centros padrão da empresa
--   (center_kind 'cost' em private.eva_finance_centers). Nenhum empresa_id fixo aqui.
--   Rateio inicial conservador, só para fornecedor sem rateio: lsx_invoice 100% Telemedicina
--   (LSX é a plataforma da telemedicina); infra_github/infra_supabase/infra_contabo 100%
--   Corporativo até a Diretoria dividir.
-- * private.eva_finance_cost_allocations: rateio por fornecedor (supplier_key = legacy_source
--   da conta a pagar) em basis points; a soma por fornecedor é 10000 (constraint trigger).
-- * private.eva_finance_center_product_keys: produto -> centro, para atribuir receita do razão.
-- * Trigger BEFORE INSERT/UPDATE em eva_finance_payables: com a flag ligada, preenche
--   cost_center_id vazio com o centro de maior fatia do fornecedor. Nunca troca centro informado.
-- * eva_finance_cost_center_result: receita (razão gerencial, só a atribuída explicitamente por
--   centro ou produto), custo (contas a pagar rateadas) e margem por centro no mês; o que não tem
--   centro aparece como "sem centro", nunca é inventado nem espalhado. O DRE do mês
--   (eva_finance_monthly_aggregates) vem junto só para conferência.
--
-- Flag eva.finance_cost_centers nasce DESLIGADA: desligada, o trigger não preenche nada.
-- Só aditiva. Não liga flag, não chama provedor, não mexe em conta approved/paid/cancelled além
-- de preencher centro vazio.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.finance_cost_centers', false)
on conflict (flag_key) do nothing;

-- Chave composta para as FKs garantirem que o centro é da mesma empresa.
create unique index if not exists eva_finance_centers_empresa_id_uidx
  on private.eva_finance_centers(empresa_id, id);

create table private.eva_finance_cost_allocations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  supplier_key text not null check (supplier_key ~ '^[a-z][a-z0-9_]{1,59}$'),
  center_id uuid not null,
  share_bps integer not null check (share_bps between 1 and 10000),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (empresa_id, supplier_key, center_id),
  foreign key (empresa_id, center_id) references private.eva_finance_centers(empresa_id, id)
);
create index eva_finance_cost_allocations_lookup_idx
  on private.eva_finance_cost_allocations(empresa_id, supplier_key, share_bps desc);
alter table private.eva_finance_cost_allocations enable row level security;
revoke all on private.eva_finance_cost_allocations from public, anon, authenticated;
grant all on private.eva_finance_cost_allocations to service_role;

create table private.eva_finance_center_product_keys (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  center_id uuid not null,
  product_key text not null references public.eva_product_catalog(product_key) on delete restrict,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (empresa_id, product_key),
  foreign key (empresa_id, center_id) references private.eva_finance_centers(empresa_id, id)
);
alter table private.eva_finance_center_product_keys enable row level security;
revoke all on private.eva_finance_center_product_keys from public, anon, authenticated;
grant all on private.eva_finance_center_product_keys to service_role;

-- Flag por empresa: override da empresa, senão o default, senão desligada.
create function private.eva_finance_cost_centers_enabled(p_empresa_id uuid) returns boolean
language sql stable set search_path = '' as $$
  select coalesce(
    (select o.enabled from private.eva_feature_flag_overrides o
      where o.empresa_id = p_empresa_id and o.flag_key = 'eva.finance_cost_centers'),
    (select d.enabled from private.eva_feature_flag_defaults d
      where d.flag_key = 'eva.finance_cost_centers'),
    false
  );
$$;
revoke all on function private.eva_finance_cost_centers_enabled(uuid) from public, anon, authenticated;
grant execute on function private.eva_finance_cost_centers_enabled(uuid) to service_role;

-- Rateio por fornecedor sempre fecha em 10000 (ou fica sem nenhuma linha).
create function private.eva_finance_cost_allocation_assert_sum(p_empresa_id uuid, p_supplier_key text)
returns void language plpgsql stable set search_path = '' as $$
declare v_count bigint; v_sum bigint;
begin
  select count(*), coalesce(sum(a.share_bps), 0) into v_count, v_sum
  from private.eva_finance_cost_allocations a
  where a.empresa_id = p_empresa_id and a.supplier_key = p_supplier_key;
  if v_count > 0 and v_sum <> 10000 then
    raise exception 'cost_allocation_sum_invalid' using errcode = '23514',
      detail = format('O rateio de %s soma %s bps; precisa somar 10000.', p_supplier_key, v_sum);
  end if;
end; $$;
revoke all on function private.eva_finance_cost_allocation_assert_sum(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_finance_cost_allocation_assert_sum(uuid, text) to service_role;

create function private.eva_finance_cost_allocations_check_sum() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op in ('INSERT', 'UPDATE') then
    perform private.eva_finance_cost_allocation_assert_sum(new.empresa_id, new.supplier_key);
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    perform private.eva_finance_cost_allocation_assert_sum(old.empresa_id, old.supplier_key);
  end if;
  return null;
end; $$;
revoke all on function private.eva_finance_cost_allocations_check_sum() from public, anon, authenticated;

create constraint trigger eva_finance_cost_allocations_sum_check
  after insert or update or delete on private.eva_finance_cost_allocations
  deferrable initially deferred
  for each row execute function private.eva_finance_cost_allocations_check_sum();

-- Trigger das contas a pagar: preenche só cost_center_id vazio, pelo rateio do fornecedor.
-- SECURITY DEFINER (justificativa): quem grava a conta (RPC DEFINER do coletor ou service_role) não lê o schema private; o trigger só lê o rateio da mesma empresa da linha e não tem GRANT para cliente.
create function private.eva_finance_payable_fill_cost_center() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_center uuid;
begin
  if new.cost_center_id is not null or new.legacy_source is null then
    return new;
  end if;
  if not private.eva_finance_cost_centers_enabled(new.empresa_id) then
    return new;
  end if;
  select a.center_id into v_center
  from private.eva_finance_cost_allocations a
  join private.eva_finance_centers c on c.id = a.center_id and c.empresa_id = a.empresa_id and c.active
  where a.empresa_id = new.empresa_id and a.supplier_key = new.legacy_source
  order by a.share_bps desc, c.code, c.id
  limit 1;
  new.cost_center_id := v_center;
  return new;
end; $$;
revoke all on function private.eva_finance_payable_fill_cost_center() from public, anon, authenticated;

create trigger eva_finance_payables_fill_cost_center
  before insert or update on public.eva_finance_payables
  for each row execute function private.eva_finance_payable_fill_cost_center();

-- Configuração completa (centros, produtos, rateio) para a tela da Diretoria.
-- SECURITY DEFINER (justificativa): lê o schema private; só o C-Level dono com org.manage na empresa (private.eva_revenda_assert_owner, 42501).
create function public.eva_finance_cost_center_config(p_empresa_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_centers jsonb; v_alloc jsonb; v_suppliers jsonb; v_products jsonb;
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id, 'code', c.code, 'name', c.name, 'active', c.active,
    'productKeys', coalesce((select jsonb_agg(k.product_key order by k.product_key)
      from private.eva_finance_center_product_keys k
      where k.empresa_id = p_empresa_id and k.center_id = c.id), '[]'::jsonb)
  ) order by c.code, c.id), '[]'::jsonb) into v_centers
  from private.eva_finance_centers c
  where c.empresa_id = p_empresa_id and c.center_kind = 'cost';

  select coalesce(jsonb_agg(jsonb_build_object(
    'supplierKey', a.supplier_key, 'centerId', a.center_id, 'shareBps', a.share_bps
  ) order by a.supplier_key, a.share_bps desc, a.center_id), '[]'::jsonb) into v_alloc
  from private.eva_finance_cost_allocations a
  where a.empresa_id = p_empresa_id;

  select coalesce(jsonb_agg(s.k order by s.k), '[]'::jsonb) into v_suppliers
  from (
    select unnest(array['lsx_invoice', 'infra_github', 'infra_supabase', 'infra_contabo']) as k
    union
    select a.supplier_key from private.eva_finance_cost_allocations a where a.empresa_id = p_empresa_id
    union
    select p.legacy_source from public.eva_finance_payables p
    where p.empresa_id = p_empresa_id and p.legacy_source ~ '^[a-z][a-z0-9_]{1,59}$'
  ) s;

  select coalesce(jsonb_agg(jsonb_build_object('productKey', pc.product_key, 'name', pc.name)
    order by pc.name, pc.product_key), '[]'::jsonb) into v_products
  from public.eva_product_catalog pc;

  return jsonb_build_object(
    'enabled', private.eva_finance_cost_centers_enabled(p_empresa_id),
    'centers', v_centers,
    'allocations', v_alloc,
    'supplierKeys', v_suppliers,
    'products', v_products
  );
end; $$;
revoke all on function public.eva_finance_cost_center_config(uuid) from public, anon;
grant execute on function public.eva_finance_cost_center_config(uuid) to authenticated, service_role;

-- Centros padrão da empresa + rateio inicial conservador (só onde ainda não há rateio).
-- SECURITY DEFINER (justificativa): grava em private.eva_finance_centers e no rateio, que o cliente não acessa; só o C-Level dono com org.manage (private.eva_revenda_assert_owner).
create function public.eva_finance_cost_center_setup_defaults(p_empresa_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
begin
  insert into private.eva_finance_centers(empresa_id, center_kind, code, name, active)
  values
    (p_empresa_id, 'cost', 'telemedicina', 'Telemedicina (MobiMedical)', true),
    (p_empresa_id, 'cost', 'mobipedidos', 'MobiPedidos', true),
    (p_empresa_id, 'cost', 'freemobi', 'FreeMobi', true),
    (p_empresa_id, 'cost', 'gestorflow', 'GestorFlow', true),
    (p_empresa_id, 'cost', 'corporativo', 'Corporativo / Infra compartilhada', true)
  on conflict (empresa_id, center_kind, code) do nothing;

  insert into private.eva_finance_cost_allocations(empresa_id, supplier_key, center_id, share_bps, updated_by)
  select p_empresa_id, d.supplier_key, c.id, 10000, v_actor
  from (values
    ('lsx_invoice', 'telemedicina'),
    ('infra_github', 'corporativo'),
    ('infra_supabase', 'corporativo'),
    ('infra_contabo', 'corporativo')
  ) d(supplier_key, center_code)
  join private.eva_finance_centers c
    on c.empresa_id = p_empresa_id and c.center_kind = 'cost' and c.code = d.center_code
  where not exists (
    select 1 from private.eva_finance_cost_allocations a
    where a.empresa_id = p_empresa_id and a.supplier_key = d.supplier_key
  );

  -- Produtos de telemedicina já cadastrados apontam para o centro Telemedicina, se livres.
  insert into private.eva_finance_center_product_keys(empresa_id, center_id, product_key, updated_by)
  select p_empresa_id, c.id, pc.product_key, v_actor
  from public.eva_product_catalog pc
  join private.eva_finance_centers c
    on c.empresa_id = p_empresa_id and c.center_kind = 'cost' and c.code = 'telemedicina'
  where pc.product_key like 'mobi\_telemedicina\_%'
  on conflict (empresa_id, product_key) do nothing;

  return public.eva_finance_cost_center_config(p_empresa_id);
end; $$;
revoke all on function public.eva_finance_cost_center_setup_defaults(uuid) from public, anon;
grant execute on function public.eva_finance_cost_center_setup_defaults(uuid) to authenticated, service_role;

-- Cria ou ajusta um centro (pelo código) e os produtos que levam receita para ele.
-- SECURITY DEFINER (justificativa): grava no schema private; só o C-Level dono com org.manage (private.eva_revenda_assert_owner).
create function public.eva_finance_cost_center_save(
  p_empresa_id uuid,
  p_code text,
  p_name text,
  p_active boolean,
  p_product_keys text[]
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_code text := lower(btrim(coalesce(p_code, '')));
  v_name text := btrim(coalesce(p_name, ''));
  v_center uuid;
  v_keys text[] := coalesce(p_product_keys, array[]::text[]);
begin
  if v_code !~ '^[a-z][a-z0-9_]{1,39}$' then
    raise exception 'cost_center_code_invalid' using errcode = '22023';
  end if;
  if char_length(v_name) < 2 or char_length(v_name) > 80 then
    raise exception 'cost_center_name_invalid' using errcode = '22023';
  end if;
  if p_active is null then
    raise exception 'cost_center_active_required' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(v_keys) k
             where not exists (select 1 from public.eva_product_catalog pc where pc.product_key = k)) then
    raise exception 'cost_center_product_unknown' using errcode = '22023';
  end if;

  insert into private.eva_finance_centers(empresa_id, center_kind, code, name, active)
  values (p_empresa_id, 'cost', v_code, v_name, p_active)
  on conflict (empresa_id, center_kind, code) do update set name = excluded.name, active = excluded.active
  returning id into v_center;

  -- Centro inativo não pode continuar recebendo rateio nem produto (falha fechada).
  if not p_active and (
    exists (select 1 from private.eva_finance_cost_allocations a
            where a.empresa_id = p_empresa_id and a.center_id = v_center)
    or cardinality(v_keys) > 0
  ) then
    raise exception 'cost_center_in_use' using errcode = '23503';
  end if;

  if exists (select 1 from private.eva_finance_center_product_keys k
             where k.empresa_id = p_empresa_id and k.product_key = any(v_keys) and k.center_id <> v_center) then
    raise exception 'cost_center_product_taken' using errcode = '23505';
  end if;

  delete from private.eva_finance_center_product_keys k
  where k.empresa_id = p_empresa_id and k.center_id = v_center and not (k.product_key = any(v_keys));
  insert into private.eva_finance_center_product_keys(empresa_id, center_id, product_key, updated_by)
  select distinct p_empresa_id, v_center, k, v_actor from unnest(v_keys) k
  on conflict (empresa_id, product_key) do nothing;

  return public.eva_finance_cost_center_config(p_empresa_id);
end; $$;
revoke all on function public.eva_finance_cost_center_save(uuid, text, text, boolean, text[]) from public, anon;
grant execute on function public.eva_finance_cost_center_save(uuid, text, text, boolean, text[]) to authenticated, service_role;

-- Substitui o rateio de um fornecedor. p_shares = [{"centerId": uuid, "shareBps": int}], soma 10000.
-- SECURITY DEFINER (justificativa): grava no schema private; só o C-Level dono com org.manage (private.eva_revenda_assert_owner).
create function public.eva_finance_cost_allocation_set(
  p_empresa_id uuid,
  p_supplier_key text,
  p_shares jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_key text := lower(btrim(coalesce(p_supplier_key, '')));
  v_count integer;
  v_distinct integer;
  v_sum bigint;
  v_valid integer;
begin
  if v_key !~ '^[a-z][a-z0-9_]{1,59}$' then
    raise exception 'cost_allocation_supplier_invalid' using errcode = '22023';
  end if;
  if p_shares is null or jsonb_typeof(p_shares) <> 'array' or jsonb_array_length(p_shares) = 0
     or jsonb_array_length(p_shares) > 20 then
    raise exception 'cost_allocation_shares_invalid' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_shares) s
             where jsonb_typeof(s) <> 'object'
                or coalesce(s->>'centerId', '') !~ '^[0-9a-fA-F-]{36}$'
                or coalesce(s->>'shareBps', '') !~ '^[0-9]{1,5}$') then
    raise exception 'cost_allocation_shares_invalid' using errcode = '22023';
  end if;

  select count(*), count(distinct (s->>'centerId')::uuid), coalesce(sum((s->>'shareBps')::bigint), 0)
  into v_count, v_distinct, v_sum
  from jsonb_array_elements(p_shares) s;
  if v_distinct <> v_count then
    raise exception 'cost_allocation_center_repeated' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_shares) s
             where (s->>'shareBps')::integer < 1 or (s->>'shareBps')::integer > 10000) then
    raise exception 'cost_allocation_shares_invalid' using errcode = '22023';
  end if;
  if v_sum <> 10000 then
    raise exception 'cost_allocation_sum_invalid' using errcode = '23514';
  end if;

  select count(*) into v_valid
  from jsonb_array_elements(p_shares) s
  join private.eva_finance_centers c
    on c.id = (s->>'centerId')::uuid and c.empresa_id = p_empresa_id and c.center_kind = 'cost' and c.active;
  if v_valid <> v_count then
    raise exception 'cost_allocation_center_invalid' using errcode = '22023';
  end if;

  delete from private.eva_finance_cost_allocations a
  where a.empresa_id = p_empresa_id and a.supplier_key = v_key;
  insert into private.eva_finance_cost_allocations(empresa_id, supplier_key, center_id, share_bps, updated_by)
  select p_empresa_id, v_key, (s->>'centerId')::uuid, (s->>'shareBps')::integer, v_actor
  from jsonb_array_elements(p_shares) s;

  return public.eva_finance_cost_center_config(p_empresa_id);
end; $$;
revoke all on function public.eva_finance_cost_allocation_set(uuid, text, jsonb) from public, anon;
grant execute on function public.eva_finance_cost_allocation_set(uuid, text, jsonb) to authenticated, service_role;

-- Resultado por centro no mês de competência.
-- Receita/deduções: razão gerencial (escopo corporate, sem share de franquia), atribuídas pelo
-- centro marcado no lançamento (profit_center_id, depois cost_center_id, casando pelo código) ou
-- pelo produto; o resto fica em "sem centro". Custo: contas a pagar não canceladas do mês
-- (competence_date, senão due_date); fornecedor com rateio divide pelo rateio (o resto do
-- arredondamento vai para a maior fatia); sem rateio, vai para o centro da conta; sem os dois,
-- "sem centro". Os custos do razão não entram por centro para não contar a conta a pagar duas vezes.
-- SECURITY DEFINER (justificativa): lê o razão e o rateio no schema private; só o C-Level dono com org.manage (private.eva_revenda_assert_owner).
create function public.eva_finance_cost_center_result(p_empresa_id uuid, p_month date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_month date;
  v_centers jsonb;
  v_unassigned jsonb;
  v_dre jsonb;
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  v_month := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;

  with centers as (
    select c.id, c.code, c.name, c.active
    from private.eva_finance_centers c
    where c.empresa_id = p_empresa_id and c.center_kind = 'cost'
  ),
  ledger as (
    select
      e.amount_cents, e.direction, s.dre_section,
      coalesce(tp.id, tc.id, pk.center_id) as center_id
    from private.eva_finance_management_entries e
    join lateral (
      select ca.dre_section from private.eva_finance_chart_accounts ca
      where ca.empresa_id = e.empresa_id and ca.code = e.account_code and ca.active
      order by ca.version desc limit 1
    ) s on true
    left join private.eva_finance_centers ep on ep.id = e.profit_center_id and ep.empresa_id = e.empresa_id
    left join centers tp on tp.code = ep.code
    left join private.eva_finance_centers ec on ec.id = e.cost_center_id and ec.empresa_id = e.empresa_id
    left join centers tc on tc.code = ec.code
    left join private.eva_finance_center_product_keys pk
      on pk.empresa_id = e.empresa_id and pk.product_key = e.product_key
    where e.empresa_id = p_empresa_id
      and e.competence_month = v_month
      and e.ledger_scope = 'corporate'
      and e.source_entity_type <> 'eva_franchise_share'
      and s.dre_section in ('gross_revenue', 'deductions')
  ),
  ledger_by_center as (
    select l.center_id,
      sum(case when l.dre_section = 'gross_revenue'
               then case when l.direction = 'credit' then l.amount_cents else -l.amount_cents end
               else 0 end)::bigint as revenue_cents,
      sum(case when l.dre_section = 'deductions'
               then case when l.direction = 'debit' then l.amount_cents else -l.amount_cents end
               else 0 end)::bigint as deductions_cents
    from ledger l
    group by l.center_id
  ),
  pay as (
    select p.id, p.amount_cents, p.legacy_source, tc.id as own_center_id
    from public.eva_finance_payables p
    left join private.eva_finance_centers pc on pc.id = p.cost_center_id and pc.empresa_id = p.empresa_id
    left join centers tc on tc.code = pc.code
    where p.empresa_id = p_empresa_id
      and p.status <> 'cancelled'
      and date_trunc('month', coalesce(p.competence_date, p.due_date))::date = v_month
  ),
  rules as (
    select a.supplier_key, a.center_id, a.share_bps,
      row_number() over (partition by a.supplier_key order by a.share_bps desc, c.code, c.id) as rn
    from private.eva_finance_cost_allocations a
    join centers c on c.id = a.center_id
    where a.empresa_id = p_empresa_id
  ),
  split as (
    select pay.id, r.center_id, r.rn, pay.amount_cents,
      (pay.amount_cents * r.share_bps) / 10000 as base_cents
    from pay join rules r on r.supplier_key = pay.legacy_source
  ),
  cost_lines as (
    select s.id, s.center_id,
      s.base_cents + case when s.rn = 1
        then s.amount_cents - sum(s.base_cents) over (partition by s.id) else 0 end as cost_cents
    from split s
    union all
    select pay.id, pay.own_center_id, pay.amount_cents
    from pay
    where not exists (select 1 from rules r where r.supplier_key = pay.legacy_source)
  ),
  cost_by_center as (
    select cl.center_id, sum(cl.cost_cents)::bigint as cost_cents, count(distinct cl.id) as payable_count
    from cost_lines cl
    group by cl.center_id
  ),
  result as (
    select c.id, c.code, c.name, c.active,
      coalesce(lc.revenue_cents, 0) as revenue_cents,
      coalesce(lc.deductions_cents, 0) as deductions_cents,
      coalesce(cc.cost_cents, 0) as cost_cents,
      coalesce(cc.payable_count, 0) as payable_count
    from centers c
    left join ledger_by_center lc on lc.center_id = c.id
    left join cost_by_center cc on cc.center_id = c.id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'code', r.code, 'name', r.name, 'active', r.active,
      'revenueCents', r.revenue_cents,
      'deductionsCents', r.deductions_cents,
      'costCents', r.cost_cents,
      'marginCents', r.revenue_cents - r.deductions_cents - r.cost_cents,
      'marginBps', case when r.revenue_cents > 0
        then ((r.revenue_cents - r.deductions_cents - r.cost_cents) * 10000) / r.revenue_cents end,
      'payableCount', r.payable_count
    ) order by r.code, r.id), '[]'::jsonb),
    jsonb_build_object(
      'revenueCents', coalesce((select lc.revenue_cents from ledger_by_center lc where lc.center_id is null), 0),
      'deductionsCents', coalesce((select lc.deductions_cents from ledger_by_center lc where lc.center_id is null), 0),
      'costCents', coalesce((select cc.cost_cents from cost_by_center cc where cc.center_id is null), 0),
      'payableCount', coalesce((select cc.payable_count from cost_by_center cc where cc.center_id is null), 0)
    )
  into v_centers, v_unassigned
  from result r;

  select jsonb_build_object(
    'grossRevenueCents', coalesce(sum(a.signed_cents) filter (where a.dre_section = 'gross_revenue'), 0),
    'deductionsCents', -coalesce(sum(a.signed_cents) filter (where a.dre_section = 'deductions'), 0),
    'directCostsCents', -coalesce(sum(a.signed_cents) filter (where a.dre_section = 'direct_costs'), 0),
    'operatingExpensesCents', -coalesce(sum(a.signed_cents) filter (where a.dre_section = 'operating_expenses'), 0)
  ) into v_dre
  from private.eva_finance_monthly_aggregates a
  where a.empresa_id = p_empresa_id and a.ledger_scope = 'corporate' and a.competence_month = v_month;

  return jsonb_build_object(
    'enabled', private.eva_finance_cost_centers_enabled(p_empresa_id),
    'month', to_char(v_month, 'YYYY-MM-DD'),
    'centers', v_centers,
    'unassigned', v_unassigned,
    'dre', v_dre
  );
end; $$;
revoke all on function public.eva_finance_cost_center_result(uuid, date) from public, anon;
grant execute on function public.eva_finance_cost_center_result(uuid, date) to authenticated, service_role;

commit;
