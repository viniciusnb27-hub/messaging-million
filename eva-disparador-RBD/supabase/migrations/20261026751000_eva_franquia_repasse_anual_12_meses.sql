-- Decisão do dono (26/10, item 5): no plano anual, o repasse da franquia desconta o custo
-- LSX de 12 meses, não de 1.
--
-- Regra que não muda: repasse = 30% x max(0, recebido - imposto - custo LSX), e
-- custo LSX = vidas cobertas x custo por vida da referência aprovada. O que muda é o número
-- de meses que o pagamento cobre:
--   * PIX do plano anual (parcela legacy_source 'eva_patient_plan_annual', 20261024270600):
--     cobre 12 meses de atendimento, então desconta 12 meses de LSX;
--   * qualquer outro pagamento (mensalidade, pós-pago, upgrade): 1 mês, como antes.
-- Antes, o anual descontava 1 mês e a franquia recebia a mais (cerca de 11 meses de LSX x 30%).
--
-- Corrige os dois lugares que fazem a conta, no corpo vivo e só onde o trecho esperado aparece
-- uma única vez (dono, grants e assinatura ficam):
--   * private.eva_franchise_accrue_share_for_payment: o lançamento congelado (snapshot ganha
--     lsxMonths);
--   * public.eva_revenda_share_statement: a prévia do extrato da franquia.
-- Lançamentos já congelados não são recalculados (em 26/10 não há nenhum em produção, e o
-- repasse continua atrás do gate). Sem flag, sem cobrança, sem chamada externa.
begin;

-- Meses de atendimento que o pagamento cobre, para o custo LSX do repasse.
create function private.eva_franchise_payment_lsx_months(p_payment_id uuid)
returns integer language sql stable set search_path='' as $$
  select case when exists(select 1 from public.eva_finance_payments p
      join public.eva_finance_installments n on n.id=p.installment_id
      where p.id=p_payment_id and n.legacy_source='eva_patient_plan_annual') then 12 else 1 end;
$$;
revoke all on function private.eva_franchise_payment_lsx_months(uuid) from public,anon,authenticated,service_role;
comment on function private.eva_franchise_payment_lsx_months(uuid) is
  'Meses de LSX descontados no repasse da franquia: 12 no PIX do plano anual, 1 nos demais (decisão do dono, 26/10).';

create function private.eva_franquia_anual_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function); v_owner oid; v_acl aclitem[];
begin
  select p.proowner,p.proacl into v_owner,v_acl from pg_catalog.pg_proc p where p.oid=p_function;
  if strpos(definition,p_marker)=0 or strpos(substr(definition,strpos(definition,p_marker)+length(p_marker)),p_marker)>0 then
    raise exception 'franquia_anual_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
  if not exists(select 1 from pg_catalog.pg_proc p where p.oid=p_function and p.proowner=v_owner and p.proacl is not distinct from v_acl) then
    raise exception 'franquia_anual_identity_changed: %',p_function;
  end if;
end; $$;
revoke all on function private.eva_franquia_anual_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_franquia_anual_patch('private.eva_franchise_accrue_share_for_payment(uuid)'::regprocedure,
  'v_lsx := v_lives::bigint*v_ref.cost_per_life_cents;',
  'v_lsx := v_lives::bigint*v_ref.cost_per_life_cents*private.eva_franchise_payment_lsx_months(p_payment_id);');
select private.eva_franquia_anual_patch('private.eva_franchise_accrue_share_for_payment(uuid)'::regprocedure,
  'lives x lsxReferencePerLife)''',
  'lives x lsxReferencePerLife x lsxMonths)''');
select private.eva_franquia_anual_patch('private.eva_franchise_accrue_share_for_payment(uuid)'::regprocedure,
  '''lsxCostCents'',v_lsx,',
  '''lsxCostCents'',v_lsx,''lsxMonths'',private.eva_franchise_payment_lsx_months(p_payment_id),');
select private.eva_franquia_anual_patch('public.eva_revenda_share_statement(uuid,uuid,date)'::regprocedure,
  'then pr.lives::bigint*pr.cost_per_life_cents end as lsx_cents',
  'then pr.lives::bigint*pr.cost_per_life_cents*private.eva_franchise_payment_lsx_months(pr.payment_id) end as lsx_cents');

drop function private.eva_franquia_anual_patch(regprocedure,text,text);

notify pgrst, 'reload schema';
commit;
