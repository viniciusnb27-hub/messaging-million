-- Trem vender, frente cobranca: multa de fidelidade automática só com aviso comprovado.
--
-- Com eva.cobranca_regras_dono ligada, o cancelamento do 30º dia lança a multa sem conferir se o cliente
-- recebeu algum aviso. Em produção essa flag está ligada e o WhatsApp transacional está em test_mode:
-- a multa pode recair sobre quem nunca foi avisado. O risco legal está em 2.4-A da auditoria de 06/11.
--
-- Regra conservadora: sem lembrete SENT da parcela que decidiu o cancelamento, o contrato é cancelado
-- como antes, mas a multa não é lançada, e abre o alerta multa_sem_aviso_comprovado com o valor cotado
-- para uma pessoa decidir. Cancelar não muda: só a multa fica de fora.
--
-- A flag é invertida de propósito. As flags nascem desligadas, e a proteção precisa valer sem depender
-- de ninguém ligar nada. eva.cobranca_multa_sem_aviso desligada exige aviso; ligada, volta ao
-- comportamento antigo. Esta é a única mudança deste trem que age com todas as flags novas desligadas,
-- e ela só retira cobrança.
--
-- Limite: SENT é o registro da régua. Em test_mode a mensagem pode ter ido a um número de teste, e o
-- banco não distingue. Ligar a régua de verdade é decisão do dono.
--
-- SECURITY DEFINER (justificativa): o helper lê a régua no schema private, sem EXECUTE para papéis da
-- API; search_path vazio. O remendo mantém OID, dono e GRANT. Migration só aditiva.
--
-- dono: a Diretoria só liga eva.cobranca_multa_sem_aviso se decidir cobrar multa sem aviso comprovado.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.cobranca_multa_sem_aviso', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function private.eva_billing_fine_notice_proven(p_empresa uuid, p_installment uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select private.eva_chips_flag(p_empresa, 'eva.cobranca_multa_sem_aviso')
    or exists (select 1 from private.eva_billing_dunning_messages m
                where m.empresa_id = p_empresa and m.installment_id = p_installment
                  and m.status = 'SENT' and m.sent_at is not null)
$$;
revoke all on function private.eva_billing_fine_notice_proven(uuid, uuid)
  from public, anon, authenticated, service_role;

do $patch$
declare v_target regprocedure := 'private.eva_billing_nonpayment_cancel(uuid,uuid,uuid,text,integer,timestamptz)'::regprocedure;
  v_def text := pg_catalog.pg_get_functiondef(v_target); v_acl aclitem[]; v_owner oid;
  v_old text := $o$if v_dono and p_kind = 'CANCEL' then$o$;
  v_new text := $n$if v_dono and p_kind = 'CANCEL' and not private.eva_billing_fine_notice_proven(p_empresa, n.id) then
    -- 20261109110006: sem aviso comprovado a multa não entra; uma pessoa decide.
    perform private.eva_cobranca_travada(p_empresa, s.product_id, 'finance.contract', c.id, 'multa_sem_aviso_comprovado',
      jsonb_build_object('installmentId', n.id, 'quotedFineCents', greatest(coalesce((q->>'fineCents')::bigint, 0), 0)));
  elsif v_dono and p_kind = 'CANCEL' then$n$;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = v_target;
  if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
    raise exception 'fine_notice_patch_mismatch';
  end if;
  execute replace(v_def, v_old, v_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'fine_notice_patch_identity_changed';
  end if;
end;
$patch$;

notify pgrst, 'reload schema';
commit;
