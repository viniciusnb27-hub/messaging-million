-- MobiPedidos: parceiros e indicação da IA de cardápio (Trem 2, frente F10).
--
-- Parceiro (agência, consultor, contador) recebe um código de indicação. A loja fica vinculada ao
-- parceiro quando usa o código no teste ou na assinatura de um módulo. Cada pagamento confirmado de
-- módulo pago gera uma linha no ledger de comissão, idempotente pelo id do evento de pagamento.
--
-- * pedidos_private.partners: parceiro, código (A-Z0-9, 4 a 20), dono do relatório (user_id do perfil
--   EVA) e comissão recorrente em bps (padrão 2500 = 25%).
-- * pedidos_private.partner_referrals: uma loja, um parceiro. O primeiro vínculo vale e não é trocado
--   por RPC (troca só por correção manual com o dono).
-- * pedidos_private.partner_products: marcação de produto elegível. Cobrança por módulo (adendo de
--   07/11): todo módulo pago é elegível por padrão; uma linha com eligible = false exclui o módulo.
--   Nenhum código de produto fixo no código.
-- * pedidos_private.partner_commission_ledger: uma linha por evento de pagamento (event_id único).
--   Status 'due' (devido), 'void' (estorno) e 'paid' (reservado; o pagamento da comissão é decisão
--   do dono, nada é pago nem repassado aqui).
--
-- RPCs:
-- * service_role (F6/coordenação chamam depois): pedidos.partner_attach_referral(p_restaurant_id, p_code),
--   pedidos.partner_record_payment(p_event_id, p_restaurant_id, p_amount_cents, p_product_code),
--   pedidos.partner_void_payment(p_event_id, p_reason), pedidos.partner_upsert(...),
--   pedidos.partner_set_product_eligibility(p_product_code, p_eligible).
--   Nunca lançam erro por regra de negócio: devolvem {ok, status} para a cobrança não quebrar.
-- * authenticated: public.eva_pedidos_partner_report(p_month) só do próprio parceiro;
--   public.eva_mobipedidos_backoffice_partners() só admin ou c_level (mesmo gate do backoffice).
--
-- Fail closed: pedidos_private.runtime_flags key 'pedidos_partners_enabled' nasce desligada. Desligada,
-- attach/record/void devolvem status 'disabled' sem gravar, e os relatórios recusam MP-PARTNER-503-DISABLED.
-- A edge que chamar estas RPCs deve checar também o env EVA_PEDIDOS_PARTNERS_ENABLED.
-- dono: Diretoria (Ederson) liga e desliga pedidos_partners_enabled e EVA_PEDIDOS_PARTNERS_ENABLED.
-- padrao-eva: nome-livre nomes pedidos.partner_* fixados pela coordenação para a F6; helpers em pedidos_private seguem mobipedidos_partner_*.
-- SECURITY DEFINER (justificativa): as tabelas ficam em pedidos_private com RLS e policy só de service_role; o acesso
-- é só por estas funções, com search_path vazio, nomes qualificados e EXECUTE restrito a service_role
-- ou a authenticated com checagem do ator no corpo.
-- Pagamento da comissão (decisão do dono, nada implementado): (a) manual mensal, Pix pela Yatta a partir
-- do relatório do backoffice, marcando 'paid' depois; (b) split Asaas na cobrança (exige walletId Asaas
-- de cada parceiro; a EVA ainda não usa split); (c) transferência Asaas automática em lote após o mês
-- fechar, com carência para estorno. Até a decisão, a comissão só fica registrada como devida.
-- Rollback: forward-fix. Desligar a flag para o recurso; as tabelas são novas e podem ficar vazias.
-- Não aplicar em produção sem o dono.

begin;

-- ---------------------------------------------------------------------------
-- 1. Tabelas.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.partners (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9]{4,20}$'),
  name text not null check (char_length(btrim(name)) between 2 and 160),
  kind text not null default 'agency' check (kind in ('agency', 'consultant', 'accountant', 'other')),
  user_id uuid,
  commission_bps integer not null default 2500 check (commission_bps between 0 and 5000),
  status text not null default 'active' check (status in ('active', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists partners_user_idx on pedidos_private.partners (user_id) where user_id is not null;

create table if not exists pedidos_private.partner_referrals (
  restaurant_id uuid primary key references pedidos.restaurants(id) on delete restrict,
  partner_id uuid not null references pedidos_private.partners(id) on delete restrict,
  code_used text not null,
  attached_at timestamptz not null default now()
);
create index if not exists partner_referrals_partner_idx on pedidos_private.partner_referrals (partner_id);

create table if not exists pedidos_private.partner_products (
  product_code text primary key check (product_code ~ '^[A-Z0-9_]{2,64}$'),
  eligible boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists pedidos_private.partner_commission_ledger (
  id uuid primary key default gen_random_uuid(),
  event_id text not null unique check (char_length(event_id) between 1 and 200),
  partner_id uuid not null references pedidos_private.partners(id) on delete restrict,
  restaurant_id uuid not null references pedidos.restaurants(id) on delete restrict,
  product_code text not null check (product_code ~ '^[A-Z0-9_]{2,64}$'),
  payment_amount_cents bigint not null check (payment_amount_cents > 0),
  commission_bps integer not null check (commission_bps between 0 and 5000),
  commission_cents bigint not null check (commission_cents >= 0),
  status text not null default 'due' check (status in ('due', 'paid', 'void')),
  void_reason text check (void_reason is null or char_length(void_reason) <= 200),
  recorded_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists partner_ledger_partner_idx
  on pedidos_private.partner_commission_ledger (partner_id, recorded_at desc);

alter table pedidos_private.partners enable row level security;
alter table pedidos_private.partner_referrals enable row level security;
alter table pedidos_private.partner_products enable row level security;
alter table pedidos_private.partner_commission_ledger enable row level security;

-- Sem acesso direto: só service_role (as RPCs são SECURITY DEFINER).
drop policy if exists partners_service_only on pedidos_private.partners;
create policy partners_service_only on pedidos_private.partners
  for all to service_role using (true) with check (true);
drop policy if exists partner_referrals_service_only on pedidos_private.partner_referrals;
create policy partner_referrals_service_only on pedidos_private.partner_referrals
  for all to service_role using (true) with check (true);
drop policy if exists partner_products_service_only on pedidos_private.partner_products;
create policy partner_products_service_only on pedidos_private.partner_products
  for all to service_role using (true) with check (true);
drop policy if exists partner_commission_ledger_service_only on pedidos_private.partner_commission_ledger;
create policy partner_commission_ledger_service_only on pedidos_private.partner_commission_ledger
  for all to service_role using (true) with check (true);

-- Índice que cobre a FK do ledger para a loja.
create index if not exists partner_ledger_restaurant_idx on pedidos_private.partner_commission_ledger (restaurant_id);

revoke all on table pedidos_private.partners, pedidos_private.partner_referrals,
  pedidos_private.partner_products, pedidos_private.partner_commission_ledger
  from public, anon, authenticated, service_role;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('pedidos_partners_enabled', false, '{}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 2. Helpers privados.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_partners_enabled()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f
                   where f.key = 'pedidos_partners_enabled'), false);
$$;

create or replace function pedidos_private.mobipedidos_partner_normalize_code(p_code text)
returns text
language sql immutable set search_path = ''
as $$
  select case when upper(btrim(coalesce(p_code, ''))) ~ '^[A-Z0-9]{4,20}$'
              then upper(btrim(p_code)) end;
$$;

revoke all on function pedidos_private.mobipedidos_partners_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_partner_normalize_code(text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. RPCs service_role (cobrança / coordenação).
-- ---------------------------------------------------------------------------
create or replace function pedidos.partner_attach_referral(p_restaurant_id uuid, p_code text)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_code text := pedidos_private.mobipedidos_partner_normalize_code(p_code);
  v_partner pedidos_private.partners;
  v_current uuid;
begin
  if not pedidos_private.mobipedidos_partners_enabled() then
    return jsonb_build_object('ok', false, 'status', 'disabled');
  end if;
  if p_restaurant_id is null or v_code is null then
    return jsonb_build_object('ok', false, 'status', 'invalid');
  end if;
  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    return jsonb_build_object('ok', false, 'status', 'unknown_store');
  end if;

  select p.* into v_partner from pedidos_private.partners p
  where p.code = v_code and p.status = 'active';
  if v_partner.id is null then
    return jsonb_build_object('ok', false, 'status', 'unknown_code');
  end if;

  -- Parceiro não indica a própria loja.
  if v_partner.user_id is not null and exists (
       select 1 from pedidos.memberships m
       where m.restaurant_id = p_restaurant_id and m.user_id = v_partner.user_id) then
    return jsonb_build_object('ok', false, 'status', 'self_referral');
  end if;

  insert into pedidos_private.partner_referrals (restaurant_id, partner_id, code_used)
  values (p_restaurant_id, v_partner.id, v_code)
  on conflict (restaurant_id) do nothing;

  select r.partner_id into v_current from pedidos_private.partner_referrals r
  where r.restaurant_id = p_restaurant_id;
  if v_current = v_partner.id then
    return jsonb_build_object('ok', true, 'status', 'attached', 'partner_code', v_code);
  end if;
  return jsonb_build_object('ok', false, 'status', 'already_attached');
end;
$$;

create or replace function pedidos.partner_record_payment(
  p_event_id text,
  p_restaurant_id uuid,
  p_amount_cents bigint,
  p_product_code text
)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_event text := btrim(coalesce(p_event_id, ''));
  v_product text := upper(btrim(coalesce(p_product_code, '')));
  v_partner pedidos_private.partners;
  v_row pedidos_private.partner_commission_ledger;
begin
  if not pedidos_private.mobipedidos_partners_enabled() then
    return jsonb_build_object('ok', false, 'status', 'disabled');
  end if;
  if char_length(v_event) not between 1 and 200 or p_restaurant_id is null
     or p_amount_cents is null or p_amount_cents <= 0 or v_product !~ '^[A-Z0-9_]{2,64}$' then
    return jsonb_build_object('ok', false, 'status', 'invalid');
  end if;

  -- Idempotência: o mesmo evento devolve a linha já gravada; payload diferente é conflito.
  select l.* into v_row from pedidos_private.partner_commission_ledger l where l.event_id = v_event;
  if v_row.id is not null then
    if v_row.restaurant_id = p_restaurant_id and v_row.payment_amount_cents = p_amount_cents
       and v_row.product_code = v_product then
      return jsonb_build_object('ok', true, 'status', 'duplicate', 'commission_cents', v_row.commission_cents);
    end if;
    return jsonb_build_object('ok', false, 'status', 'event_conflict');
  end if;

  if exists (select 1 from pedidos_private.partner_products pp
             where pp.product_code = v_product and not pp.eligible) then
    return jsonb_build_object('ok', false, 'status', 'product_not_eligible');
  end if;

  select p.* into v_partner
  from pedidos_private.partner_referrals r
  join pedidos_private.partners p on p.id = r.partner_id
  where r.restaurant_id = p_restaurant_id;
  if v_partner.id is null then
    return jsonb_build_object('ok', false, 'status', 'no_referral');
  end if;
  if v_partner.status <> 'active' then
    return jsonb_build_object('ok', false, 'status', 'partner_inactive');
  end if;

  insert into pedidos_private.partner_commission_ledger
    (event_id, partner_id, restaurant_id, product_code, payment_amount_cents, commission_bps, commission_cents)
  values (v_event, v_partner.id, p_restaurant_id, v_product, p_amount_cents, v_partner.commission_bps,
          (p_amount_cents * v_partner.commission_bps) / 10000)
  on conflict (event_id) do nothing
  returning * into v_row;

  if v_row.id is null then
    -- Corrida com outra chamada do mesmo evento: a outra gravou.
    return jsonb_build_object('ok', true, 'status', 'duplicate');
  end if;
  return jsonb_build_object('ok', true, 'status', 'recorded', 'commission_cents', v_row.commission_cents);
end;
$$;

create or replace function pedidos.partner_void_payment(p_event_id text, p_reason text default null)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_status text;
begin
  if not pedidos_private.mobipedidos_partners_enabled() then
    return jsonb_build_object('ok', false, 'status', 'disabled');
  end if;
  select l.status into v_status from pedidos_private.partner_commission_ledger l
  where l.event_id = btrim(coalesce(p_event_id, '')) for update;
  if v_status is null then
    return jsonb_build_object('ok', false, 'status', 'not_found');
  end if;
  if v_status = 'void' then
    return jsonb_build_object('ok', true, 'status', 'duplicate');
  end if;
  if v_status = 'paid' then
    -- Comissão já paga não volta sozinha: fica para acerto manual.
    return jsonb_build_object('ok', false, 'status', 'already_paid');
  end if;
  update pedidos_private.partner_commission_ledger l
  set status = 'void', void_reason = left(nullif(btrim(coalesce(p_reason, '')), ''), 200), updated_at = now()
  where l.event_id = btrim(p_event_id);
  return jsonb_build_object('ok', true, 'status', 'voided');
end;
$$;

create or replace function pedidos.partner_upsert(
  p_code text,
  p_name text,
  p_kind text default 'agency',
  p_user_id uuid default null,
  p_commission_bps integer default 2500,
  p_status text default 'active'
)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_code text := pedidos_private.mobipedidos_partner_normalize_code(p_code);
  v_id uuid;
begin
  if v_code is null then
    raise exception 'MP-PARTNER-422-CODE' using errcode = 'P0001';
  end if;
  insert into pedidos_private.partners (code, name, kind, user_id, commission_bps, status)
  values (v_code, btrim(p_name), coalesce(p_kind, 'agency'), p_user_id, coalesce(p_commission_bps, 2500),
          coalesce(p_status, 'active'))
  on conflict (code) do update
    set name = excluded.name, kind = excluded.kind, user_id = excluded.user_id,
        commission_bps = excluded.commission_bps, status = excluded.status, updated_at = now()
  returning id into v_id;
  -- Mudar a comissão não reescreve o ledger: cada linha guarda o bps do pagamento.
  return jsonb_build_object('ok', true, 'partner_id', v_id, 'code', v_code);
end;
$$;

create or replace function pedidos.partner_set_product_eligibility(p_product_code text, p_eligible boolean)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_product text := upper(btrim(coalesce(p_product_code, '')));
begin
  if v_product !~ '^[A-Z0-9_]{2,64}$' or p_eligible is null then
    raise exception 'MP-PARTNER-422-PRODUCT' using errcode = 'P0001';
  end if;
  insert into pedidos_private.partner_products (product_code, eligible)
  values (v_product, p_eligible)
  on conflict (product_code) do update set eligible = excluded.eligible, updated_at = now();
  return jsonb_build_object('ok', true, 'product_code', v_product, 'eligible', p_eligible);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Relatórios (authenticated).
-- ---------------------------------------------------------------------------
-- Do próprio parceiro: lojas indicadas (só nome e data), ledger do mês e totais. Sem PII de cliente final.
create or replace function public.eva_pedidos_partner_report(p_month date default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tz constant text := 'America/Sao_Paulo';
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone v_tz)::date))::date;
  v_from timestamptz := v_month::timestamp at time zone v_tz;
  v_to timestamptz := (v_month + interval '1 month')::timestamp at time zone v_tz;
  v_partner pedidos_private.partners;
  v_user uuid := pedidos_private.current_user_id();
begin
  if not pedidos_private.mobipedidos_partners_enabled() then
    raise exception 'MP-PARTNER-503-DISABLED' using errcode = 'P0001';
  end if;
  if v_user is null then
    raise exception 'MP-PARTNER-403' using errcode = '42501';
  end if;
  select p.* into v_partner from pedidos_private.partners p where p.user_id = v_user;
  if v_partner.id is null then
    raise exception 'MP-PARTNER-403' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'month', v_month,
    'partner', jsonb_build_object('code', v_partner.code, 'name', v_partner.name, 'kind', v_partner.kind,
                                  'status', v_partner.status, 'commission_bps', v_partner.commission_bps),
    'stores', coalesce((
      select jsonb_agg(jsonb_build_object('restaurant_id', r.id, 'name', r.name, 'attached_at', ref.attached_at)
                       order by ref.attached_at desc)
      from pedidos_private.partner_referrals ref
      join pedidos.restaurants r on r.id = ref.restaurant_id
      where ref.partner_id = v_partner.id), '[]'::jsonb),
    'month_entries', coalesce((
      select jsonb_agg(jsonb_build_object('recorded_at', l.recorded_at, 'store_name', r.name,
                                          'product_code', l.product_code,
                                          'payment_amount_cents', l.payment_amount_cents,
                                          'commission_bps', l.commission_bps,
                                          'commission_cents', l.commission_cents, 'status', l.status)
                       order by l.recorded_at desc)
      from pedidos_private.partner_commission_ledger l
      join pedidos.restaurants r on r.id = l.restaurant_id
      where l.partner_id = v_partner.id and l.recorded_at >= v_from and l.recorded_at < v_to), '[]'::jsonb),
    'totals', (
      select jsonb_build_object(
        'month_due_cents', coalesce(sum(l.commission_cents) filter (
          where l.status = 'due' and l.recorded_at >= v_from and l.recorded_at < v_to), 0),
        'due_cents', coalesce(sum(l.commission_cents) filter (where l.status = 'due'), 0),
        'paid_cents', coalesce(sum(l.commission_cents) filter (where l.status = 'paid'), 0))
      from pedidos_private.partner_commission_ledger l
      where l.partner_id = v_partner.id)
  );
end;
$$;

-- Yatta (admin ou c_level): parceiros, lojas indicadas e comissão devida. Sem PII de cliente final.
create or replace function public.eva_mobipedidos_backoffice_partners()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  if not pedidos_private.mobipedidos_partners_enabled() then
    raise exception 'MP-PARTNER-503-DISABLED' using errcode = 'P0001';
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'partners', coalesce((
      select jsonb_agg(jsonb_build_object(
          'partner_id', p.id, 'code', p.code, 'name', p.name, 'kind', p.kind, 'status', p.status,
          'commission_bps', p.commission_bps, 'has_login', p.user_id is not null,
          'stores', (select count(*) from pedidos_private.partner_referrals ref where ref.partner_id = p.id),
          'due_cents', (select coalesce(sum(l.commission_cents), 0) from pedidos_private.partner_commission_ledger l
                        where l.partner_id = p.id and l.status = 'due'),
          'paid_cents', (select coalesce(sum(l.commission_cents), 0) from pedidos_private.partner_commission_ledger l
                         where l.partner_id = p.id and l.status = 'paid'),
          'last_payment_at', (select max(l.recorded_at) from pedidos_private.partner_commission_ledger l
                              where l.partner_id = p.id))
        order by p.name)
      from pedidos_private.partners p), '[]'::jsonb),
    'excluded_products', coalesce((
      select jsonb_agg(pp.product_code order by pp.product_code)
      from pedidos_private.partner_products pp where not pp.eligible), '[]'::jsonb)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. GRANTs.
-- ---------------------------------------------------------------------------
revoke all on function pedidos.partner_attach_referral(uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.partner_record_payment(text, uuid, bigint, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.partner_void_payment(text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.partner_upsert(text, text, text, uuid, integer, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.partner_set_product_eligibility(text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.eva_pedidos_partner_report(date) from public, anon;
revoke all on function public.eva_mobipedidos_backoffice_partners() from public, anon;

grant execute on function pedidos.partner_attach_referral(uuid, text) to service_role;
grant execute on function pedidos.partner_record_payment(text, uuid, bigint, text) to service_role;
grant execute on function pedidos.partner_void_payment(text, text) to service_role;
grant execute on function pedidos.partner_upsert(text, text, text, uuid, integer, text) to service_role;
grant execute on function pedidos.partner_set_product_eligibility(text, boolean) to service_role;
grant execute on function public.eva_pedidos_partner_report(date) to authenticated;
grant execute on function public.eva_mobipedidos_backoffice_partners() to authenticated;

commit;
