-- Pente fino 09/11, lote auth, achado 2: a recuperação de senha do paciente
-- (Edge eva-patient-password-recovery) troca a senha por auth.admin.updateUserById,
-- que não encerra as sessões já emitidas. Uma sessão roubada continuava viva.
-- Esta RPC apaga todas as sessões e refresh tokens do usuário logo após a troca e revoga os
-- aparelhos do login nativo do paciente (private.eva_patient_auth_devices), como já faz
-- eva_patient_test_reset_prepare: sem isso o aparelho guardado religaria a sessão pelo PIN.
-- O supabase-js não tem revogação por user_id (auth.admin.signOut exige o JWT da sessão).
--
-- SECURITY DEFINER (justificativa): apaga linhas de auth.sessions e auth.refresh_tokens e revoga
-- private.eva_patient_auth_devices, que nenhum papel da API alcança. search_path vazio, confere auth.role() = service_role
-- e o GRANT é só para service_role (a Edge com a chave de serviço).
-- Aditiva: só cria a função; não muda nenhuma tabela.

create or replace function public.eva_auth_revoke_user_sessions(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_sessions integer := 0;
  v_tokens integer := 0;
  v_devices integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role required' using errcode = '42501';
  end if;
  if p_user_id is null then
    return jsonb_build_object('outcome', 'INVALID');
  end if;
  -- Tokens antigos sem session_id não caem no cascade da sessão.
  delete from auth.refresh_tokens t where t.user_id = p_user_id::text;
  get diagnostics v_tokens = row_count;
  delete from auth.sessions s where s.user_id = p_user_id;
  get diagnostics v_sessions = row_count;
  update private.eva_patient_auth_devices
     set revoked_at = coalesce(revoked_at, now()), ciphertext = null, pin_hash = null,
         unlocked_until = now(), version = version + 1, refresh_lease = null, refresh_lease_until = null
   where user_id = p_user_id and (revoked_at is null or ciphertext is not null or pin_hash is not null);
  get diagnostics v_devices = row_count;
  return jsonb_build_object('outcome', 'REVOKED', 'sessions', v_sessions, 'refreshTokens', v_tokens,
    'devices', v_devices);
end; $$;

revoke all on function public.eva_auth_revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.eva_auth_revoke_user_sessions(uuid) to service_role;
