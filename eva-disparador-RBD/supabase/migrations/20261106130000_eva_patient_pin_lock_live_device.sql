-- dono: Ederson
-- A pausa do PIN conta falhas por CPF, de qualquer aparelho. Quem sabe um CPF alheio erra 5 vezes
-- e trava o destrave do dono, que a cada 15 minutos precisa do PIN no aparelho onde já está logado.
-- Aparelho com sessão viva daquele mesmo CPF passa a responder só pelas próprias falhas (o limite
-- continua valendo para ele); todo o resto segue na pausa por CPF, que um código do WhatsApp tira.

begin;

-- SECURITY DEFINER (justificativa): como private.eva_patient_auth_pin_lock_state, lê tabelas privadas
-- e auth.sessions. Sem grant a ninguém; só eva_patient_auth_command, definer, chama.
create function private.eva_patient_auth_pin_lock_state_for_device(
  p_identifier text, p_identifier_hash text, p_browser_hash text, p_token_hash text)
returns text language plpgsql stable security definer set search_path='' as $$
declare
  v_user uuid := private.eva_patient_auth_resolve_identifier(p_identifier);
  v_since timestamptz;
  v_day bigint;
  v_recent bigint;
begin
  if v_user is null or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' or not exists(
    select 1 from private.eva_patient_auth_devices d
    join auth.sessions s on s.id = d.native_session_id and s.user_id = d.user_id
    where d.token_hash = p_token_hash and d.user_id = v_user and d.revoked_at is null
      and d.expires_at > now() and d.ciphertext is not null
      and (s.not_after is null or s.not_after > now())) then
    return private.eva_patient_auth_pin_lock_state(p_identifier_hash);
  end if;
  select coalesce(max(a.created_at), '-infinity'::timestamptz) into v_since
    from private.eva_patient_auth_pin_attempts a
    where a.identifier_hash = p_identifier_hash and a.outcome in ('SUCCESS', 'RESET');
  select count(*) filter (where a.created_at > now() - interval '24 hours'),
         count(*) filter (where a.created_at > now() - interval '15 minutes')
    into v_day, v_recent
    from private.eva_patient_auth_pin_attempts a
    where a.identifier_hash = p_identifier_hash and a.browser_hash = p_browser_hash
      and a.outcome = 'FAILURE' and a.created_at > v_since;
  return case when v_day >= 10 then 'hard' when v_recent >= 5 then 'soft' else 'open' end;
end; $$;
revoke all on function private.eva_patient_auth_pin_lock_state_for_device(text, text, text, text)
  from public, anon, authenticated, service_role;

-- O corpo com o pin_login está no meio da cadeia de wrappers de eva_patient_auth_command. Troca só a
-- chamada da pausa; mesma guarda de 20261026500000 (uma ocorrência, dono e segurança iguais).
do $patch$
declare
  v_old constant text := 'v_lock:=private.eva_patient_auth_pin_lock_state(v_identifier_hash);';
  v_new constant text := 'v_lock:=private.eva_patient_auth_pin_lock_state_for_device(v_identifier,v_identifier_hash,v_browser,p_payload->>''token_hash'');';
  v_target regprocedure;
  b pg_catalog.pg_proc;
  a pg_catalog.pg_proc;
  d text;
begin
  select p.oid::regprocedure into strict v_target
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private' and position(v_old in p.prosrc) > 0;
  select * into strict b from pg_catalog.pg_proc where oid = v_target;
  d := pg_catalog.pg_get_functiondef(v_target);
  if (length(d) - length(replace(d, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'patient_pin_lock_definition_mismatch: %', v_target;
  end if;
  execute replace(d, v_old, v_new);
  select * into strict a from pg_catalog.pg_proc where oid = v_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
    or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
    or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'patient_pin_lock_security_changed: %', v_target;
  end if;
end;
$patch$;

commit;
