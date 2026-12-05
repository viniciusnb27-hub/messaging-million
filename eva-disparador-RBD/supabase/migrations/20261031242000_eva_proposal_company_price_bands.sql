-- Trem 50 / F50-E: preço do plano Empresa (MobiMedical) na proposta do vendedor. Decisão do dono (29/10):
-- a Empresa segue a mesma queda da pessoa física.
--   1 vida 39,90 · 2 vidas 59,90 · 3 vidas 89,90 · 4 vidas 108,90 · 5 vidas 127,90
--   acima de 5: + 19,90 por vida (6 = 147,80; 10 = 227,40); máximo 50 vidas (não havia máximo na
--   regra antiga, que ia até 1001+ vidas; 50 é o limite pedido pelo dono para quando não houver regra).
-- Antes: 39,90 por vida (4 vidas = 159,60) e faixas por vida a partir de 5.
--
-- A regra é DADO na tabela de preços da proposta (private.eva_sales_proposal_price_tiers), não constante
-- no código: cada faixa ganha band_amount_cents (preço total no número mínimo de vidas da faixa) e reusa
-- extra_person_amount_cents (20261031241300) como valor por vida acima do mínimo da faixa. O C-level
-- (Diretoria) troca a tabela por public.eva_sales_proposal_company_price_save, que grava uma tabela nova
-- com vigência a partir de hoje; a tela lê por public.eva_sales_proposal_company_price_table.
--
-- Vale só para propostas novas (e propostas ainda abertas que o vendedor salvar de novo). Nenhuma
-- proposta aceita, contrato ou cobrança muda: só eva_seller_proposal_quote/save leem a tabela, e a
-- cobrança usa o valor gravado no contrato (monthly_amount_cents / gross_amount_cents).
--
-- Catálogo do portal: o PIX pré-pago da Empresa passa pelo catálogo COMPANY_1..4 (LSX Individual 203),
-- que ainda cobra 39,90 por vida (7980/11970/15960 fixos na constraint de eva_patient_plan_offer_terms
-- e na aprovação da oferta). A conversão da proposta exige o preço do catálogo igual ao da proposta
-- (sales_proposal_price_mismatch), então o pré-pago só aceita proposta com o preço do catálogo; com a
-- tabela nova isso é só 1 vida. 2 a 50 vidas vão por fatura mensal (pós-pago, com a autorização da
-- Diretoria por CNPJ). Nenhum código de plano novo no Asaas ou na LSX.
--
-- Aditiva: uma coluna nova, funções redefinidas com a mesma assinatura e os mesmos grants, duas RPCs
-- novas e as faixas novas (as antigas ficam como histórico). Sem efeito externo.
--
-- FLAG eva.proposta_empresa_preco_faixa (nasce DESLIGADA): desligada, a cotação, a proposta, a tabela
-- de preços e o PIX ficam exatamente como hoje (39,90 por vida pelas faixas antigas, PIX de 1 a 4
-- vidas); as faixas novas ficam gravadas mas ignoradas. Ligada, vale a regra nova acima. O catálogo do
-- portal (COMPANY_1..4) não é tocado aqui: a troca de preço desses planos é tarefa separada, com OK do
-- dono, e deve vir antes de ligar a flag (senão Empresa de 2 a 4 vidas deixa de fechar por PIX).
begin;

-- dono: liga e desliga o dono (Ederson), só depois de reprecificar o catálogo COMPANY_1..4 do portal.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.proposta_empresa_preco_faixa', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter table private.eva_sales_proposal_price_tiers
  add column if not exists band_amount_cents integer
    check (band_amount_cents is null or band_amount_cents > 0);
comment on column private.eva_sales_proposal_price_tiers.band_amount_cents is
  'Empresa: preço total no min_lives da faixa; acima dele soma extra_person_amount_cents por vida.';

-- Preço do PIX pré-pago da Empresa que o catálogo do portal aceita hoje: COMPANY_1..4 a 39,90 por vida
-- (espelho da conversão 20261019140200 e da constraint de eva_patient_plan_offer_terms).
create or replace function private.eva_sales_proposal_company_prepaid_ok(
  p_lives integer,
  p_unit_amount_cents integer,
  p_monthly_amount_cents bigint
)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $function$
  select coalesce(p_lives between 1 and 4 and p_unit_amount_cents = 3990
    and p_monthly_amount_cents = 3990::bigint * p_lives, false);
$function$;
revoke all on function private.eva_sales_proposal_company_prepaid_ok(integer, integer, bigint)
  from public, anon, authenticated, service_role;

-- Grava uma tabela de Empresa: p_amounts[i] = preço de i vidas; acima de array_length(p_amounts),
-- soma p_extra por vida, até p_max vidas. Uma vigência por dia: regravar no mesmo dia troca a tabela.
-- INVOKER: só a migration e a RPC do C-level (DEFINER) chamam; sem GRANT para os papéis da API.
create or replace function private.eva_sales_proposal_company_bands_apply(
  p_empresa_id uuid,
  p_amounts integer[],
  p_extra integer,
  p_max integer,
  p_effective_from date,
  p_source text
)
returns void
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_n integer := coalesce(array_length(p_amounts, 1), 0);
  v_i integer;
begin
  if p_empresa_id is null or p_effective_from is null or v_n < 1 or v_n > 20
    or p_extra is null or p_extra <= 0 or p_max is null or p_max < v_n or p_max > 100000
    or exists (select 1 from unnest(p_amounts) a where a is null or a <= 0)
    or exists (select 1 from generate_series(2, v_n) i where p_amounts[i] <= p_amounts[i - 1]) then
    raise exception 'sales_proposal_company_price_invalid' using errcode = '22023';
  end if;
  delete from private.eva_sales_proposal_price_tiers
   where empresa_id = p_empresa_id and customer_kind = 'COMPANY' and plan_code = 'COMPANY_LIVES'
     and effective_from = p_effective_from;
  for v_i in 1..v_n loop
    insert into private.eva_sales_proposal_price_tiers
      (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from,
       band_amount_cents, extra_person_amount_cents)
    values
      (p_empresa_id, 'COMPANY', 'COMPANY_LIVES', v_i, case when v_i = v_n then p_max else v_i end,
       -- unit_amount_cents = preço de 1 vida (referência do catálogo pré-pago; não multiplica mais).
       p_amounts[1], p_source, p_effective_from, p_amounts[v_i],
       case when v_i = v_n then p_extra end);
  end loop;
end;
$function$;
revoke all on function private.eva_sales_proposal_company_bands_apply(uuid, integer[], integer, integer, date, text)
  from public, anon, authenticated, service_role;

-- Tabela do dono para o tenant MobiMedical (o mesmo que recebeu as faixas da 20261019130000).
select private.eva_sales_proposal_company_bands_apply(seed.empresa_id, array[3990, 5990, 8990, 10890, 12790],
  1990, 50, date '2026-10-29', 'dono-20261029-empresa-queda-pf')
from (
  select distinct tier.empresa_id
  from private.eva_sales_proposal_price_tiers tier
  where tier.customer_kind = 'COMPANY' and tier.source = 'eden/03-empresas-b2b.md'
) seed;

-- SECURITY DEFINER (justificativa): a função já era DEFINER (20261019130000); lê a tabela de preços do
-- schema private, que o navegador não alcança. Não escreve nada, search_path vazio, sem GRANT para
-- ninguém (só é chamada por dentro das RPCs de cotar e salvar proposta, que conferem o vendedor e o lead).
create or replace function private.eva_sales_proposal_price(
  p_empresa_id uuid,
  p_customer_kind text,
  p_plan_code text,
  p_lives integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_tier private.eva_sales_proposal_price_tiers;
  v_lives integer := p_lives;
  v_extra integer := 0;
  v_from date;
  v_company_max integer;
  v_monthly bigint;
  v_bands boolean := false;
begin
  if p_customer_kind = 'PERSON' then
    v_lives := case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3 end;
  elsif p_customer_kind <> 'COMPANY' or p_plan_code is distinct from 'COMPANY_LIVES' then
    v_lives := null;
  end if;
  if v_lives is null or v_lives < 1 or v_lives > 100000 then
    raise exception 'sales_proposal_plan_invalid' using errcode = '22023';
  end if;

  -- Empresa com a flag ligada e faixas novas gravadas: só a tabela nova vigente mais recente vale
  -- (uma vida fora dela é recusada, nunca cai numa faixa antiga). Flag desligada: as faixas antigas,
  -- exatamente como antes (as linhas com band_amount_cents são ignoradas).
  if p_customer_kind = 'COMPANY'
    and private.eva_chips_flag(p_empresa_id, 'eva.proposta_empresa_preco_faixa') then
    select max(tier.effective_from) into v_from
    from private.eva_sales_proposal_price_tiers tier
    where tier.empresa_id = p_empresa_id and tier.customer_kind = 'COMPANY'
      and tier.plan_code = 'COMPANY_LIVES' and tier.effective_from <= current_date
      and tier.band_amount_cents is not null;
    v_bands := v_from is not null;
    select case when bool_or(tier.max_lives is null) then null else max(tier.max_lives) end
      into v_company_max
    from private.eva_sales_proposal_price_tiers tier
    where tier.empresa_id = p_empresa_id and tier.customer_kind = 'COMPANY'
      and tier.plan_code = 'COMPANY_LIVES' and tier.effective_from = v_from
      and tier.band_amount_cents is not null;
  end if;

  select tier.* into v_tier
  from private.eva_sales_proposal_price_tiers tier
  where tier.empresa_id = p_empresa_id
    and tier.customer_kind = p_customer_kind
    and tier.plan_code = p_plan_code
    and tier.effective_from <= current_date
    and (p_customer_kind = 'PERSON'
      or ((tier.band_amount_cents is not null) = v_bands
        and (not v_bands or tier.effective_from = v_from)
        and v_lives >= tier.min_lives
        and (tier.max_lives is null or v_lives <= tier.max_lives)))
  order by tier.effective_from desc, tier.min_lives desc
  limit 1;
  if not found then
    if v_bands then
      raise exception 'sales_proposal_company_lives_exceeded' using errcode = '22023';
    end if;
    raise exception 'sales_proposal_price_unavailable' using errcode = '22023';
  end if;

  -- Familiar com pessoas a mais: vidas pedidas (nulo = 3), limitadas pela regra do produto.
  if p_customer_kind = 'PERSON' and p_plan_code = 'FAMILY' and p_lives is not null and p_lives <> 3 then
    if p_lives < 3 or v_tier.extra_person_amount_cents is null
      or p_lives > coalesce(v_tier.extra_person_max_lives, 3) then
      raise exception 'sales_proposal_plan_invalid' using errcode = '22023';
    end if;
    if not private.eva_chips_flag(p_empresa_id, 'eva.proposta_familiar_vidas') then
      raise exception 'sales_proposal_family_lives_disabled' using errcode = '22023';
    end if;
    v_lives := p_lives;
    v_extra := (p_lives - 3) * v_tier.extra_person_amount_cents;
  end if;

  if p_customer_kind = 'COMPANY' then
    v_monthly := case
      when v_tier.band_amount_cents is not null then
        v_tier.band_amount_cents::bigint
          + (v_lives - v_tier.min_lives)::bigint * coalesce(v_tier.extra_person_amount_cents, 0)
      else v_tier.unit_amount_cents::bigint * v_lives end;
  else
    v_monthly := v_tier.unit_amount_cents::bigint + v_extra;
  end if;

  return jsonb_build_object(
    'lives', v_lives,
    'unitAmountCents', v_tier.unit_amount_cents,
    'extraPersonAmountCents', case when p_customer_kind = 'PERSON' then v_tier.extra_person_amount_cents end,
    'extraPersonMaxLives', case when p_customer_kind = 'PERSON' then v_tier.extra_person_max_lives end,
    'monthlyAmountCents', v_monthly,
    'maxLives', case when p_customer_kind = 'COMPANY' then v_company_max end,
    'priceBands', v_bands,
    'prepaidAvailable', p_customer_kind = 'PERSON'
      or (v_bands and private.eva_sales_proposal_company_prepaid_ok(v_lives, v_tier.unit_amount_cents, v_monthly))
      or (not v_bands and v_lives between 1 and 4),
    'tier', jsonb_build_object(
      'minLives', v_tier.min_lives,
      'maxLives', v_tier.max_lives,
      'unitAmountCents', v_tier.unit_amount_cents,
      'bandAmountCents', v_tier.band_amount_cents,
      'extraLifeAmountCents', case when p_customer_kind = 'COMPANY' then v_tier.extra_person_amount_cents end,
      'source', v_tier.source,
      'effectiveFrom', v_tier.effective_from
    )
  );
end;
$function$;
revoke all on function private.eva_sales_proposal_price(uuid, text, text, integer)
  from public, anon, authenticated, service_role;

-- Flag desligada: a regra de hoje (PIX da Empresa até 4 vidas). Ligada: o PIX pré-pago da Empresa só
-- aceita proposta com o preço do catálogo COMPANY_1..4. Mesmo gatilho, agora também quando o valor muda.
create or replace function private.eva_sales_proposal_company_prepaid_guard()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if new.customer_kind = 'COMPANY' and new.billing_mode = 'PREPAID' then
    if private.eva_chips_flag(new.empresa_id, 'eva.proposta_empresa_preco_faixa') then
      if not private.eva_sales_proposal_company_prepaid_ok(new.lives, new.unit_amount_cents, new.monthly_amount_cents) then
        raise exception 'sales_proposal_prepaid_company_unavailable' using errcode = '22023';
      end if;
    elsif new.lives > 4 then
      raise exception 'sales_proposal_prepaid_company_unavailable' using errcode = '22023';
    end if;
  end if;
  return new;
end;
$function$;
revoke all on function private.eva_sales_proposal_company_prepaid_guard()
  from public, anon, authenticated, service_role;
drop trigger if exists eva_sales_proposal_company_prepaid_guard on private.eva_sales_proposals;
create trigger eva_sales_proposal_company_prepaid_guard
  before insert or update of customer_kind, billing_mode, lives, unit_amount_cents, monthly_amount_cents
  on private.eva_sales_proposals
  for each row execute function private.eva_sales_proposal_company_prepaid_guard();

-- Leitura da tabela vigente da Empresa (Tabela de preços e contador de vidas da proposta).
-- SECURITY DEFINER (justificativa): a tabela fica no schema private; só devolve preço (nenhum dado de
-- cliente) e exige o mesmo acesso da cotação ou acesso à empresa no CRM (private.crm_has_empresa_access).
create or replace function public.eva_sales_proposal_company_price_table(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_from date;
begin
  -- Mesmo acesso da cotação (dono único ou membro ativo com sales.proposal.manage) ou acesso à
  -- empresa no CRM (gestão da franquia na Tabela de preços).
  if p_empresa_id is null or auth.uid() is null or not (
    coalesce(private.eva_is_active_single_owner(auth.uid()), false)
    or coalesce(private.crm_has_empresa_access(p_empresa_id), false)
    or (
      exists (
        select 1
        from public.crm_empresa_members member
        join public.crm_empresas empresa on empresa.id = member.empresa_id and empresa.active
        where member.empresa_id = p_empresa_id and member.user_id = auth.uid() and member.active
      )
      and 'sales.proposal.manage' = any(private.eva_effective_capabilities(p_empresa_id, auth.uid()))
    )
  ) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;
  -- Flag desligada (ou sem faixas novas): enabled=false e a tela segue como hoje (catálogo do portal).
  if private.eva_chips_flag(p_empresa_id, 'eva.proposta_empresa_preco_faixa') then
    select max(tier.effective_from) into v_from
    from private.eva_sales_proposal_price_tiers tier
    where tier.empresa_id = p_empresa_id and tier.customer_kind = 'COMPANY'
      and tier.plan_code = 'COMPANY_LIVES' and tier.effective_from <= current_date
      and tier.band_amount_cents is not null;
  end if;
  if v_from is null then
    return jsonb_build_object('enabled', false, 'effectiveFrom', null, 'maxLives', null, 'bands', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'enabled', true,
    'effectiveFrom', v_from,
    'maxLives', (select case when bool_or(tier.max_lives is null) then null else max(tier.max_lives) end
      from private.eva_sales_proposal_price_tiers tier
      where tier.empresa_id = p_empresa_id and tier.customer_kind = 'COMPANY'
        and tier.plan_code = 'COMPANY_LIVES' and tier.effective_from = v_from),
    'bands', coalesce((select jsonb_agg(jsonb_build_object(
        'minLives', tier.min_lives,
        'maxLives', tier.max_lives,
        'amountCents', coalesce(tier.band_amount_cents::bigint, tier.unit_amount_cents::bigint * tier.min_lives),
        'unitAmountCents', case when tier.band_amount_cents is null then tier.unit_amount_cents end,
        'extraLifeAmountCents', case when tier.band_amount_cents is not null then tier.extra_person_amount_cents end)
        order by tier.min_lives)
      from private.eva_sales_proposal_price_tiers tier
      where tier.empresa_id = p_empresa_id and tier.customer_kind = 'COMPANY'
        and tier.plan_code = 'COMPANY_LIVES' and tier.effective_from = v_from), '[]'::jsonb)
  );
end;
$function$;
revoke all on function public.eva_sales_proposal_company_price_table(uuid) from public, anon, service_role;
grant execute on function public.eva_sales_proposal_company_price_table(uuid) to authenticated;

-- O C-level troca a tabela da Empresa: {"amountsCents":[preço de 1 vida, de 2, ...],
-- "extraLifeAmountCents": n, "maxLives": n, "reason": "..."}; vale a partir de hoje para propostas
-- novas. Nada muda em proposta aceita, contrato ou cobrança.
-- SECURITY DEFINER (justificativa): grava na tabela private de preços; só a Diretoria
-- (private.eva_diretoria_actor_assert: perfil ativo, membro com org.manage e C-level), com evento no
-- eva_event_ledger.
create or replace function public.eva_sales_proposal_company_price_save(p_empresa_id uuid, p_input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid;
  v_amounts integer[];
  v_reason text := btrim(coalesce(p_input->>'reason', ''));
  v_before jsonb;
begin
  v_actor := private.eva_diretoria_actor_assert(p_empresa_id);
  if jsonb_typeof(p_input) is distinct from 'object'
    or p_input - array['amountsCents', 'extraLifeAmountCents', 'maxLives', 'reason'] <> '{}'::jsonb
    or jsonb_typeof(p_input->'amountsCents') is distinct from 'array'
    or jsonb_typeof(p_input->'extraLifeAmountCents') is distinct from 'number'
    or jsonb_typeof(p_input->'maxLives') is distinct from 'number'
    or exists (select 1 from jsonb_array_elements(p_input->'amountsCents') e
      where jsonb_typeof(e) <> 'number' or (e #>> '{}') !~ '^[0-9]{1,9}$')
    or (p_input->>'extraLifeAmountCents') !~ '^[0-9]{1,9}$'
    or (p_input->>'maxLives') !~ '^[0-9]{1,6}$'
    or length(v_reason) not between 3 and 1000 then
    raise exception 'sales_proposal_company_price_invalid' using errcode = '22023';
  end if;
  select array_agg((e #>> '{}')::integer order by o) into v_amounts
  from jsonb_array_elements(p_input->'amountsCents') with ordinality as x(e, o);

  v_before := public.eva_sales_proposal_company_price_table(p_empresa_id);
  perform private.eva_sales_proposal_company_bands_apply(p_empresa_id, v_amounts,
    (p_input->>'extraLifeAmountCents')::integer, (p_input->>'maxLives')::integer, current_date,
    'c-level:' || v_actor::text);

  insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa_id, 'sales_proposal_price', p_empresa_id, 'sales.proposal.company_price.changed',
    jsonb_build_object('before', v_before, 'after', public.eva_sales_proposal_company_price_table(p_empresa_id),
      'reason', v_reason, 'effectiveFrom', current_date, 'externalEffects', false),
    v_actor);
  return public.eva_sales_proposal_company_price_table(p_empresa_id);
end;
$function$;
revoke all on function public.eva_sales_proposal_company_price_save(uuid, jsonb) from public, anon, service_role;
grant execute on function public.eva_sales_proposal_company_price_save(uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
