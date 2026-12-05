-- Fix F13 (teste do dono, 29/10): a Eva responde "você já tem cadastro / está ativo" pelo telefone
-- da própria conversa, em vez de "não consigo consultar". Só leitura; devolve só ACTIVE/NONE e se
-- há plano ativo, nunca CPF, nome, telefone ou id. Aditiva: uma função nova, nada alterado.
begin;

-- SECURITY DEFINER (justificativa): cruza lead, vínculo de login, identidade e direito do paciente,
-- tabelas que o service_role da Edge não lê direto; search_path vazio, checa service_role por dentro
-- e só o service_role pode executar. Nenhuma escrita.
create function public.eva_whatsapp_chat_account_status(p_conversation_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare conv record; v_lead public.crm_leads; v_phone text; v_now timestamptz := now(); v_active boolean; v_plan boolean;
begin
  perform private.eva_whatsapp_chat_require_service();
  select c.id, c.empresa_id, c.contact_number into conv from public.conversations c where c.id = p_conversation_id;
  if conv.id is null or not private.eva_whatsapp_chat_enabled(conv.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  v_phone := private.eva_patient_principal_phone(conv.contact_number);
  select * into v_lead from public.crm_leads
   where conversation_id = p_conversation_id and empresa_id = conv.empresa_id limit 1;
  if v_lead.id is null or v_phone is null then
    return jsonb_build_object('outcome', 'NONE');
  end if;
  select exists(
    select 1 from public.eva_client_auth_links al
      join public.eva_identity_profiles ip on ip.user_id = al.user_id and ip.status = 'active'
      join auth.users u on u.id = al.user_id and u.deleted_at is null
       and (u.banned_until is null or u.banned_until <= v_now)
     where al.empresa_id = conv.empresa_id and al.client_id = v_lead.id and al.status = 'ACTIVE'
       and (private.eva_patient_principal_phone(ip.phone) = v_phone
         or private.eva_patient_principal_phone(u.phone) = v_phone)
  ) into v_active;
  if not v_active then
    return jsonb_build_object('outcome', 'NONE');
  end if;
  select exists(
    select 1 from public.eva_clinic_entitlements e
     where e.empresa_id = conv.empresa_id and e.client_id = v_lead.id and e.status = 'ACTIVE'
       and e.valid_from <= v_now and (e.valid_until is null or e.valid_until > v_now)
  ) into v_plan;
  return jsonb_build_object('outcome', 'ACTIVE', 'hasPlan', v_plan);
end $$;
revoke all on function public.eva_whatsapp_chat_account_status(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_account_status(uuid) to service_role;

commit;
