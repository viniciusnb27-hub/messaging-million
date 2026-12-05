-- Trem 50: dois achados médios da revisão da correção do Trem 49 (forward-fix aditivo; as migrations do
-- Trem 49 não mudam).
-- 1. Redeem do acesso inicial limitado: o select do handoff no redeem repetido passa a travar a linha
--    (for update) antes de conferir e contar o CPF errado (redeem_failed_attempts, 20261031240100).
--    Assim dois redeems ao mesmo tempo do mesmo link nunca leem o contador velho. Patch pelo texto vivo
--    de private.eva_patient_limited_first_access_apply: o trecho precisa aparecer exatamente uma vez.
-- 2. Destinatários extras dos alertas do C-level: o limite de 10 conta só os extras da empresa dos alertas
--    (empresa_id, 20261031240800), não os de todas as empresas.
-- Mesmas assinaturas, dono, ACL, DEFINER e search_path. Nenhum envio, provedor ou flag.
-- dono: Ederson (Diretoria); sem flag nova.
begin;

do $patch$
declare
  v_def text := pg_get_functiondef('private.eva_patient_limited_first_access_apply(text,jsonb)'::regprocedure);
  v_old text := $old$        and h.guest_state='INITIAL_ACCESS_ONLY' and h.expires_at>v_now;
    if found then$old$;
  v_new text := $new$        and h.guest_state='INITIAL_ACCESS_ONLY' and h.expires_at>v_now
      for update of h;
    if found then$new$;
begin
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'limited_first_access_redeem_lock_patch_mismatch';
  end if;
  execute replace(v_def, v_old, v_new);
end
$patch$;

-- Mesmo contrato de 20261031240800; o limite de 10 extras passa a ser por empresa.
-- SECURITY DEFINER (justificativa): grava tabela private; confere o C-level titular; GRANT só para authenticated.
create or replace function public.eva_clevel_alert_recipient_save(
  p_id uuid, p_label text, p_phone text, p_active boolean default true) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'); v_id uuid;
  v_empresa uuid;
begin
  perform private.eva_f14_assert_owner();
  if v_phone !~ '^\d{12,13}$' then
    raise exception 'Número inválido. Use DDI+DDD+número, por exemplo 5511999998888.'
      using errcode = '22023', hint = 'numero_invalido';
  end if;
  if p_label is null or char_length(btrim(p_label)) < 2 then
    raise exception 'Informe um nome.' using errcode = '22023', hint = 'nome_obrigatorio';
  end if;
  v_empresa := private.eva_clevel_alert_empresa();
  if p_id is null then
    if (select count(*) from private.eva_clevel_alert_recipients r
         where r.empresa_id is not distinct from v_empresa) >= 10 then
      raise exception 'Limite de 10 números.' using errcode = '22023', hint = 'limite_numeros';
    end if;
    insert into private.eva_clevel_alert_recipients(label, phone, active, created_by, empresa_id)
    values (btrim(p_label), v_phone, coalesce(p_active, true), auth.uid(), v_empresa) returning id into v_id;
  else
    update private.eva_clevel_alert_recipients
       set label = btrim(p_label), phone = v_phone, active = coalesce(p_active, true), updated_at = now(),
           empresa_id = coalesce(empresa_id, v_empresa)
     where id = p_id returning id into v_id;
    if v_id is null then
      raise exception 'Número não encontrado.' using errcode = 'P0002', hint = 'numero_nao_encontrado';
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
revoke all on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) from public, anon, service_role;
grant execute on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) to authenticated;

commit;
