-- /entrada-clinica para quem JÁ é paciente (teste real do dono, 29/10, forward-fix da F3).
--
-- O link do WhatsApp abre o acesso inicial limitado (cadastro + 1ª consulta grátis). Para quem
-- já tem conta no portal (vínculo ACTIVE do lead, ou o mesmo CPF numa conta de paciente), a
-- tela oferecia "cadastro com consulta grátis" de novo. Esta RPC só diz, para o handoff já
-- confirmado com o CPF, se a pessoa já tem conta; a tela então mostra "Entrar" (login) e não
-- oferece cadastro. Nenhum dado pessoal sai, nada é gravado, sem flag nova (só muda o texto e o
-- caminho da tela; o login continua com CPF + PIN ou código do WhatsApp).
-- Revisão do trem 49: (a) a conta só conta se for da empresa do handoff (h.empresa_id), nos dois
-- caminhos (vínculo do lead e mesmo CPF); (b) o redeem repetido de um link já confirmado ganhou
-- limite por link, no padrão do portal (contador com teto 5, como initial_pin_failed_attempts):
-- 5 CPFs diferentes do confirmado e o link deixa de aceitar, para não virar oráculo de CPF.
begin;

alter table private.eva_patient_whatsapp_clinic_guest_handoffs
  add column if not exists redeem_failed_attempts integer not null default 0
    check (redeem_failed_attempts between 0 and 5);

-- Patch pelo texto vivo de private.eva_patient_limited_first_access_apply (20261026480100): o trecho
-- precisa aparecer exatamente uma vez, senão a migration falha. Dono, ACL, DEFINER e search_path iguais.
do $patch$
declare
  v_def text := pg_get_functiondef('private.eva_patient_limited_first_access_apply(text,jsonb)'::regprocedure);
  v_old text := $old$    if found then
      if v_handoff.cpf_sha256 is distinct from encode(sha256(convert_to(p_payload->>'cpf_digits','UTF8')),'hex')
        or not exists($old$;
  v_new text := $new$    if found then
      -- Limite por link (trem 49): 5 CPFs diferentes do confirmado e o link trava.
      if v_handoff.redeem_failed_attempts>=5 then return '{}'::jsonb; end if;
      if v_handoff.cpf_sha256 is distinct from encode(sha256(convert_to(p_payload->>'cpf_digits','UTF8')),'hex') then
        update private.eva_patient_whatsapp_clinic_guest_handoffs
           set redeem_failed_attempts=least(redeem_failed_attempts+1,5),updated_at=v_now
         where id=v_handoff.id;
        return '{}'::jsonb;
      end if;
      if v_handoff.cpf_sha256 is distinct from encode(sha256(convert_to(p_payload->>'cpf_digits','UTF8')),'hex')
        or not exists($new$;
begin
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'limited_first_access_redeem_patch_mismatch';
  end if;
  execute replace(v_def, v_old, v_new);
end
$patch$;

-- SECURITY DEFINER (justificativa): lê o handoff (schema private), os vínculos de login do lead
-- e as contas de paciente; EXECUTE só para service_role (a Edge eva-patient-clinic-handoff), e a
-- primeira linha recusa outro papel. Devolve só um booleano.
create function public.eva_patient_limited_first_access_has_account(p_handoff_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare h private.eva_patient_whatsapp_clinic_guest_handoffs;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_limited_first_access_denied' using errcode = '42501';
  end if;
  select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = p_handoff_id and expires_at > now();
  if h.id is null then return jsonb_build_object('hasAccount', false); end if;
  return jsonb_build_object('hasAccount',
    exists(select 1 from public.eva_client_auth_links l
      join private.eva_patient_auth_accounts a on a.user_id = l.user_id and a.empresa_id = h.empresa_id
      where l.client_id = h.lead_id and l.empresa_id = h.empresa_id and l.status = 'ACTIVE')
    or exists(select 1 from public.eva_identity_profiles i
      join private.eva_patient_auth_accounts a on a.user_id = i.user_id and a.empresa_id = h.empresa_id
      where i.status = 'active' and i.cpf_digits is not null
        and encode(extensions.digest(i.cpf_digits, 'sha256'), 'hex') = h.cpf_sha256));
end $$;
revoke all on function public.eva_patient_limited_first_access_has_account(uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_limited_first_access_has_account(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
