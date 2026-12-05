-- Direito de arrependimento (CDC art. 49) configurável, e o PA pago termina na desistência.
--
-- 1. Flag eva.patient_plan_withdrawal_period (padrão LIGADA). Ligada, uma pessoa
--    física que cancela até 7 dias depois da ativação desiste sem multa
--    (fineReason WITHDRAWAL_PERIOD): o acesso termina na hora e o C-Level recebe a
--    pendência de reembolso (20261019230400). Desligada, o mesmo cancelamento é um
--    cancelamento antecipado comum: multa de 30% sobre os meses restantes e acesso
--    até o fim do período pago. O dono decidiu não oferecer a desistência (o
--    cliente faz a consulta grátis antes), mas o art. 49 vale para contratação
--    fora do estabelecimento e não pode ser afastado por contrato: a flag só deve
--    ser desligada com parecer do advogado e com nova versão dos Termos de Uso
--    (a v1 promete o arrependimento). Desligar é por empresa, por
--    public.eva_admin_set_feature_flag (exige motivo e fica auditado). Sem linha de
--    flag, vale LIGADA (falha fechada a favor do consumidor).
-- 2. Refaz o PR #586: na desistência, os direitos PA ativos ligados aos pagamentos
--    confirmados deste contrato passam a EXPIRED com validade = access_until (nunca
--    antes de valid_from, por causa do CHECK). Antes, quem desistia e ia receber o
--    dinheiro de volta seguia abrindo pronto atendimento pago até o fim do mês.
--    Cancelamento fora da desistência não muda: o direito vale até o fim do ciclo
--    pago, que já é o access_until.
--
-- Patch de trecho (mesma técnica de 20261019230400): só o trecho exato é trocado;
-- OID, dono, grants, security definer, search_path e volatilidade são conferidos.
-- Definição inesperada faz a migration falhar fechada. Nenhum provedor é chamado.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values ('eva.patient_plan_withdrawal_period',true)
on conflict (flag_key) do nothing;

create function private.eva_patient_plan_withdrawal_enabled(p_empresa_id uuid)
returns boolean language sql stable set search_path='' as $$
  select coalesce((select coalesce(o.enabled,d.enabled)
    from private.eva_feature_flag_defaults d
    left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id
    where d.flag_key='eva.patient_plan_withdrawal_period'),true);
$$;
revoke all on function private.eva_patient_plan_withdrawal_enabled(uuid) from public,anon,authenticated,service_role;

create function private.eva_withdrawal_flag_patch_20261022(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'withdrawal_flag_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'withdrawal_flag_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_withdrawal_flag_patch_20261022(regprocedure,text,text) from public,anon,authenticated,service_role;

-- 1. The quote offers the withdrawal only while the flag is on. The reason is in
-- the quote hash, so a quote shown before a flag change is refused on confirm.
select private.eva_withdrawal_flag_patch_20261022('private.eva_finance_contract_fidelity_quote(uuid,timestamptz)',
$old$if coalesce(person,false) and as_of<=c.fidelity_starts_on+7 then reason:='WITHDRAWAL_PERIOD';$old$,
$new$if coalesce(person,false) and as_of<=c.fidelity_starts_on+7
      and private.eva_patient_plan_withdrawal_enabled(c.empresa_id) then reason:='WITHDRAWAL_PERIOD';$new$);

-- 2. A withdrawal ends the paid PA with the access.
select private.eva_withdrawal_flag_patch_20261022('public.eva_patient_plan_cancel(uuid,text,text,text)',
$old$  v_product:=coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',$old$,
$new$  -- A withdrawal ends the paid PA with the access (20261023110400).
  if x.fine_reason='WITHDRAWAL_PERIOD' then
    update public.eva_clinic_entitlements ent
      set status='EXPIRED',
          valid_until=greatest(ent.valid_from,least(coalesce(ent.valid_until,x.access_until),x.access_until)),
          updated_at=now()
      from private.eva_clinic_received_entitlements receipt
        join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
        join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id
      where receipt.entitlement_id=ent.id and ent.entitlement_type='PA' and ent.status='ACTIVE';
  end if;
  v_product:=coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',$new$);

drop function private.eva_withdrawal_flag_patch_20261022(regprocedure,text,text);

commit;
