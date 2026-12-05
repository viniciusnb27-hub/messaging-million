-- Trem 52 / F52-E: catálogo de Empresa do portal (COMPANY_1..4) no preço novo do dono (29/10), atrás da
-- MESMA flag da proposta, eva.proposta_empresa_preco_faixa (20261031242000, nasce DESLIGADA).
--   1 vida 39,90 · 2 vidas 59,90 · 3 vidas 89,90 · 4 vidas 108,90 (PIX pré-pago do portal)
--   5 a 50 vidas: fatura mensal (pós-pago) no valor da proposta: 127,90 + 19,90 por vida acima de 5.
--
-- Por que: o aceite da proposta (eva_patient_sales_proposal_accept) exige o preço do catálogo igual ao
-- da proposta (sales_proposal_price_mismatch). Com a tabela nova e o catálogo a 39,90 por vida, só a
-- Empresa de 1 vida fechava por PIX.
--
-- Flag DESLIGADA: nada muda. O catálogo continua 39,90 por vida (COMPANY_2..4 = 79,80 / 119,70 / 159,60),
-- a aprovação do C-level só aceita esses valores, e o portal só vende as ofertas nesses valores.
-- Flag LIGADA: a aprovação do C-level de COMPANY_2..4 passa a exigir 59,90 / 89,90 / 108,90, o portal só
-- vende a oferta aprovada no preço novo (a antiga, a 39,90 por vida, sai da vitrine) e a proposta de 2 a
-- 4 vidas pode ir por PIX. Sem oferta aprovada no preço novo, Empresa de 2 a 4 vidas fica sem PIX (a
-- proposta pós-paga continua).
--
-- 5 ou mais vidas: NÃO há plano novo no catálogo, no Asaas nem na LSX. O contrato pós-pago da Empresa
-- (20261019140100/20261019170000) já é genérico por número de vidas: lives_count e monthly_amount_cents
-- vêm da proposta, a fatura mensal sai desse valor, e cada vida é um Individual (203) na LSX. A proposta
-- (20261031242000) já calcula o valor; aqui nada muda nesse caminho.
--
-- Quem já é cliente não muda de preço: contratos, parcelas, assinaturas e cobranças guardam o próprio
-- valor (gross_amount_cents, monthly_amount_cents, eva_patient_plan_subscriptions.amount_cents); o
-- checkout de um contrato já preparado confere a oferta do próprio contrato (c.offer_id), não a vitrine.
-- Nenhuma oferta é criada, aprovada ou pausada aqui (regra das ofertas aprovadas pelo C-level).
--
-- Aditiva: duas funções novas (INVOKER, sem GRANT), as constraints de preço do catálogo ampliadas
-- (os valores antigos continuam válidos), e trechos exatos trocados na aprovação e na vitrine
-- (mesma técnica de 20261023142100: OID, dono, grants e segurança conferidos). Sem efeito externo.
begin;

-- Preço do catálogo de Empresa por vidas. p_faixa = flag eva.proposta_empresa_preco_faixa ligada.
-- Fora de 1 a 4 vidas: nulo (o catálogo não tem plano; 5+ vidas é pós-pago).
create function private.eva_patient_plan_company_price_cents(p_lives integer, p_faixa boolean)
returns bigint
language sql
immutable
security invoker
set search_path = ''
as $function$
  select case
    when p_lives is null or p_lives not between 1 and 4 then null
    when coalesce(p_faixa, false) then (array[3990, 5990, 8990, 10890])[p_lives]::bigint
    else 3990::bigint * p_lives
  end;
$function$;
revoke all on function private.eva_patient_plan_company_price_cents(integer, boolean)
  from public, anon, authenticated, service_role;

-- Preço que o catálogo de Empresa vende hoje para a empresa (lê a flag). Nulo fora de COMPANY_1..4.
-- INVOKER: chamada só por dentro da aprovação e da vitrine (DEFINER); sem GRANT para a API.
create function private.eva_patient_plan_company_catalog_amount(p_empresa_id uuid, p_plan_code text)
returns bigint
language sql
stable
security invoker
set search_path = ''
as $function$
  select case when p_plan_code in ('COMPANY_1', 'COMPANY_2', 'COMPANY_3', 'COMPANY_4') then
    private.eva_patient_plan_company_price_cents(substr(p_plan_code, 9)::integer,
      private.eva_chips_flag(p_empresa_id, 'eva.proposta_empresa_preco_faixa'))
  end;
$function$;
revoke all on function private.eva_patient_plan_company_catalog_amount(uuid, text)
  from public, anon, authenticated, service_role;

-- Constraints do catálogo: as de 20261023142100 mais COMPANY_2..4 no preço novo (LSX 203).
alter table private.eva_patient_plan_offer_terms
  drop constraint eva_patient_plan_offer_terms_price_capacity_check,
  drop constraint eva_patient_plan_offer_terms_provider_catalog_check;
alter table private.eva_patient_plan_offer_terms
  add constraint eva_patient_plan_offer_terms_price_capacity_check check(
    (plan_code = 'INDIVIDUAL' and amount_cents = 3990 and total_lives = 1)
    or (plan_code = 'DUAL' and amount_cents = 5990 and total_lives = 2)
    or (plan_code = 'FAMILY' and amount_cents = 9990 and total_lives = 4)
    or (plan_code = 'FAMILY' and amount_cents = 8990 and total_lives = 3)
    or (plan_code = 'FAMILY_PLUS_1' and amount_cents = 10890 and total_lives = 4)
    or (plan_code = 'FAMILY_PLUS_2' and amount_cents = 12790 and total_lives = 5)
    or (plan_code = 'COMPANY_1' and amount_cents = 3990 and total_lives = 1)
    or (plan_code = 'COMPANY_2' and amount_cents in (7980, 5990) and total_lives = 2)
    or (plan_code = 'COMPANY_3' and amount_cents in (11970, 8990) and total_lives = 3)
    or (plan_code = 'COMPANY_4' and amount_cents in (15960, 10890) and total_lives = 4)),
  add constraint eva_patient_plan_offer_terms_provider_catalog_check check(
    (catalog_version is null and provider_plan_id is null and binding_command_id is null)
    or (catalog_version is not null and catalog_version = 'mobimedical-20261007-v2'
      and provider_plan_id is not null and binding_command_id is not null and
      ((plan_code = 'INDIVIDUAL' and amount_cents = 3990 and total_lives = 1 and provider_plan_id = 203)
        or (plan_code = 'DUAL' and amount_cents = 5990 and total_lives = 2 and provider_plan_id = 204)
        or (plan_code = 'FAMILY' and amount_cents = 8990 and total_lives = 3 and provider_plan_id = 206)
        or (plan_code = 'FAMILY_PLUS_1' and amount_cents = 10890 and total_lives = 4 and provider_plan_id = 206)
        or (plan_code = 'FAMILY_PLUS_2' and amount_cents = 12790 and total_lives = 5 and provider_plan_id = 206)
        or (plan_code = 'COMPANY_1' and amount_cents = 3990 and total_lives = 1 and provider_plan_id = 203)
        or (plan_code = 'COMPANY_2' and amount_cents in (7980, 5990) and total_lives = 2 and provider_plan_id = 203)
        or (plan_code = 'COMPANY_3' and amount_cents in (11970, 8990) and total_lives = 3 and provider_plan_id = 203)
        or (plan_code = 'COMPANY_4' and amount_cents in (15960, 10890) and total_lives = 4 and provider_plan_id = 203))));

create function private.eva_patient_plan_company_band_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $function$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'patient_plan_company_band_definition_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
    or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
    or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'patient_plan_company_band_security_changed: %', p_target;
  end if;
end; $function$;
revoke all on function private.eva_patient_plan_company_band_patch(regprocedure, text, text)
  from public, anon, authenticated, service_role;

-- Aprovação do C-level: o preço esperado de COMPANY_2..4 segue a flag (desligada = 39,90 por vida).
select private.eva_patient_plan_company_band_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
  $old$when 'COMPANY_2' then 7980 when 'COMPANY_3' then 11970 when 'COMPANY_4' then 15960 end;$old$,
  $new$when 'COMPANY_2' then private.eva_patient_plan_company_catalog_amount(p_empresa_id,'COMPANY_2')
  when 'COMPANY_3' then private.eva_patient_plan_company_catalog_amount(p_empresa_id,'COMPANY_3')
  when 'COMPANY_4' then private.eva_patient_plan_company_catalog_amount(p_empresa_id,'COMPANY_4') end;$new$);

-- Vitrine (prepare, contexto do paciente, catálogo público): COMPANY_2..4 só no preço da flag. Desligada,
-- só as ofertas a 39,90 por vida, que são todas as que existem hoje.
select private.eva_patient_plan_company_band_patch('private.eva_patient_plan_current_offer_id(uuid,uuid,text)',
  $old$and t.catalog_version='mobimedical-20261007-v2'$old$,
  $new$and t.catalog_version='mobimedical-20261007-v2'
  and (t.plan_code not in ('COMPANY_2','COMPANY_3','COMPANY_4')
   or t.amount_cents=private.eva_patient_plan_company_catalog_amount(t.empresa_id,t.plan_code))$new$);

drop function private.eva_patient_plan_company_band_patch(regprocedure, text, text);

-- Proposta (20261031242000): com a flag ligada, o PIX pré-pago da Empresa aceita o preço do catálogo
-- novo (1 a 4 vidas). Só é chamada com a flag ligada (cotação com faixas e gatilho do PIX); desligada,
-- a regra antiga do gatilho (PIX até 4 vidas) continua igual.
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
    and p_monthly_amount_cents = private.eva_patient_plan_company_price_cents(p_lives, true), false);
$function$;
revoke all on function private.eva_sales_proposal_company_prepaid_ok(integer, integer, bigint)
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
