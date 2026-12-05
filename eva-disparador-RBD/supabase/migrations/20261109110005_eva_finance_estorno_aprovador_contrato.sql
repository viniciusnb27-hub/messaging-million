-- Trem vender, frente cobranca (6.3-A): quem aprova o estorno passa a depender do contrato.
--
-- eva_finance_refund_approver olha só a empresa: qualquer supervisor com equipe ativa aprova estorno de
-- qualquer cliente. Com um único diretor, a supervisora de uma franquia aprovaria dinheiro da
-- MobiMedical de clientes que não são dela.
--
-- Agora decidir e fechar pedido incerto exigem, além da regra de antes, uma destas condições:
--   * Diretoria: dono único ou c_level ativo da empresa do pedido;
--   * supervisor de uma equipe ativa em que o vendedor do contrato é membro ativo.
-- Contrato sem vendedor fica só com a Diretoria. Quem pediu continua sem poder aprovar.
--
-- Sem flag nova: o estorno pela EVA inteiro já está atrás de eva.finance_estorno, desligada, então nada
-- muda em produção. Uma flag aqui manteria a brecha como opção. A lista ganha canDecide por item; o
-- canDecide geral continua como está.
--
-- Consequência para o dono: com um único diretor, o pedido dele sobre contrato sem vendedor não tem
-- quem aprove. É o efeito desejado da segregação, e pede um 2º diretor antes de ligar a flag.
--
-- SECURITY DEFINER (justificativa): o helper lê equipes e contrato para o auth.uid() da sessão, sem
-- EXECUTE para papéis da API; search_path vazio. Os remendos mantêm OID, dono e GRANT. Migration só
-- aditiva.
begin;

create function private.eva_finance_refund_can_decide(p_payment_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select coalesce((
    select private.eva_finance_refund_approver(c.empresa_id) and (
      private.eva_is_active_single_owner(auth.uid())
      or exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = c.empresa_id and m.user_id = auth.uid() and m.active and m.role = 'c_level')
      or exists (select 1 from public.commercial_teams t
                   join public.commercial_team_members tm on tm.team_id = t.id and tm.active
                  where t.empresa_id = c.empresa_id and t.active and t.supervisor_user_id = auth.uid()
                    and tm.seller_user_id = c.seller_user_id))
      from public.eva_finance_payments p
      join public.eva_finance_installments i on i.id = p.installment_id
      join public.eva_finance_contracts c on c.id = i.contract_id and c.empresa_id = p.empresa_id
     where p.id = p_payment_id), false);
$$;
revoke all on function private.eva_finance_refund_can_decide(uuid) from public, anon, authenticated, service_role;

do $patch$
declare v_target regprocedure; v_def text; v_acl aclitem[]; v_owner oid; v_old text; v_new text; v_item record;
begin
  for v_item in
    select * from (values
      ('public.eva_finance_refund_decide(uuid,boolean,text)',
       $o$if r.id is null or not private.eva_finance_refund_approver(r.empresa_id) then$o$,
       $n$if r.id is null or not private.eva_finance_refund_can_decide(r.payment_id) then$n$),
      ('public.eva_finance_refund_resolve(uuid,text,text)',
       $o$if r.id is null or not private.eva_finance_refund_approver(r.empresa_id) then$o$,
       $n$if r.id is null or not private.eva_finance_refund_can_decide(r.payment_id) then$n$),
      ('public.eva_finance_refund_list(uuid,integer)',
       $o$'requestedByMe', r.requested_by = auth.uid(), 'decidedAt', r.decided_at,$o$,
       $n$'requestedByMe', r.requested_by = auth.uid(), 'decidedAt', r.decided_at,
        'canDecide', private.eva_finance_refund_can_decide(r.payment_id) and r.requested_by <> auth.uid(),$n$)
    ) as t(target, old_text, new_text)
  loop
    v_target := v_item.target::regprocedure; v_old := v_item.old_text; v_new := v_item.new_text;
    v_def := pg_catalog.pg_get_functiondef(v_target);
    select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = v_target;
    if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
      raise exception 'refund_approver_patch_mismatch: %', v_target;
    end if;
    execute replace(v_def, v_old, v_new);
    if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_target
        and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
      raise exception 'refund_approver_patch_identity_changed: %', v_target;
    end if;
  end loop;
end;
$patch$;

notify pgrst, 'reload schema';
commit;
