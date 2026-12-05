-- Trem 50 / F50-J item 12: proposta Pessoa física com Familiar de 3 a N vidas.
-- O valor por pessoa a mais (R$ 19,00, decisão do dono de 22/10) passa a morar na tabela de preços da
-- proposta, não no código da tela. O servidor continua calculando o preço a partir de plano + vidas
-- (a RPC de salvar rejeita campo desconhecido, então um valor mandado pelo cliente é ignorado).
-- Aditiva: duas colunas novas e a função de preço redefinida com a mesma assinatura e os mesmos grants.
-- Mais de 3 vidas só vale com a flag eva.proposta_familiar_vidas LIGADA (nasce desligada): antes de
-- ligar, a conversão da proposta em contrato precisa mapear Familiar 4/5 vidas para FAMILY_PLUS_1/2.
begin;

-- dono: não ligar antes de a conversão da proposta aceita mapear FAMILY_PLUS_1/2 no portal.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.proposta_familiar_vidas', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter table private.eva_sales_proposal_price_tiers
  add column if not exists extra_person_amount_cents integer
    check (extra_person_amount_cents is null or extra_person_amount_cents > 0),
  add column if not exists extra_person_max_lives integer
    check (extra_person_max_lives is null or extra_person_max_lives >= 4);

-- Regra do produto MobiMedical: Familiar (titular + 2) + R$ 19,00 por pessoa a mais, até 5 vidas
-- (o catálogo do portal vende FAMILY_PLUS_1 e FAMILY_PLUS_2, no máximo 5 vidas).
update private.eva_sales_proposal_price_tiers
   set extra_person_amount_cents = 1900, extra_person_max_lives = 5
 where customer_kind = 'PERSON' and plan_code = 'FAMILY'
   and extra_person_amount_cents is null;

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
begin
  if p_customer_kind = 'PERSON' then
    v_lives := case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3 end;
  elsif p_customer_kind <> 'COMPANY' or p_plan_code is distinct from 'COMPANY_LIVES' then
    v_lives := null;
  end if;
  if v_lives is null or v_lives < 1 or v_lives > 100000 then
    raise exception 'sales_proposal_plan_invalid' using errcode = '22023';
  end if;

  select tier.* into v_tier
  from private.eva_sales_proposal_price_tiers tier
  where tier.empresa_id = p_empresa_id
    and tier.customer_kind = p_customer_kind
    and tier.plan_code = p_plan_code
    and tier.effective_from <= current_date
    and (p_customer_kind = 'PERSON'
      or (v_lives >= tier.min_lives and (tier.max_lives is null or v_lives <= tier.max_lives)))
  order by tier.effective_from desc, tier.min_lives desc
  limit 1;
  if not found then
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

  return jsonb_build_object(
    'lives', v_lives,
    'unitAmountCents', v_tier.unit_amount_cents,
    'extraPersonAmountCents', v_tier.extra_person_amount_cents,
    'extraPersonMaxLives', v_tier.extra_person_max_lives,
    'monthlyAmountCents',
      case when p_customer_kind = 'COMPANY' then v_tier.unit_amount_cents::bigint * v_lives
           else v_tier.unit_amount_cents::bigint + v_extra end,
    'tier', jsonb_build_object(
      'minLives', v_tier.min_lives,
      'maxLives', v_tier.max_lives,
      'unitAmountCents', v_tier.unit_amount_cents,
      'source', v_tier.source,
      'effectiveFrom', v_tier.effective_from
    )
  );
end;
$function$;
revoke all on function private.eva_sales_proposal_price(uuid, text, text, integer)
  from public, anon, authenticated, service_role;

commit;
