-- dono: Ederson
-- App MobiMedical (F2): exclusão de conta e registro de push.
-- Tudo aditivo. O envio de push fica OFF (flag eva.patient_push_send); aqui só se registra o token.
--
-- SECURITY DEFINER (justificativa): o paciente não tem USAGE no schema private, onde fica a
-- tabela de dispositivos, e a prova do aparelho
-- (private.eva_patient_auth_session_allowed) só é chamável por função definer. Como as outras RPCs
-- eva_patient_* (20261017130000, 20261019140000), cada função age só para auth.uid(), exige a
-- conta nativa do paciente com a prova x-eva-patient-proof válida, tem search_path vazio e GRANT
-- apenas para authenticated (REVOKE de public, anon e service_role).

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.patient_push_send', false)
on conflict (flag_key) do nothing;

-- ── Push: dispositivos do app ───────────────────────────────────────────────────────────
create table if not exists private.eva_patient_push_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  device_hash text not null check (char_length(device_hash) between 16 and 128),
  platform text not null check (platform in ('ios', 'android')),
  push_token text not null check (char_length(push_token) between 16 and 4096),
  app_version text check (app_version is null or char_length(app_version) between 1 and 32),
  app_variant text not null check (char_length(app_variant) between 1 and 32),
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  unique (device_hash)
);
create index if not exists eva_patient_push_devices_user_idx
  on private.eva_patient_push_devices (user_id);
create index if not exists eva_patient_push_devices_token_idx
  on private.eva_patient_push_devices (push_token);

alter table private.eva_patient_push_devices enable row level security;
revoke all on private.eva_patient_push_devices from public, anon, authenticated, service_role;

-- Ninguém lê ou grava a tabela direto: o acesso é só pela RPC. A policy deixa isso explícito.
drop policy if exists eva_patient_push_devices_no_direct_access on private.eva_patient_push_devices;
create policy eva_patient_push_devices_no_direct_access on private.eva_patient_push_devices
  for all to anon, authenticated using (false) with check (false);

create or replace function public.eva_patient_push_device_register(
  p_device_hash text, p_platform text, p_push_token text, p_app_version text, p_app_variant text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := private.eva_patient_privacy_actor();
  v_hash text := btrim(coalesce(p_device_hash, ''));
  v_token text := btrim(coalesce(p_push_token, ''));
  v_version text := nullif(left(btrim(coalesce(p_app_version, '')), 32), '');
  v_variant text := btrim(coalesce(p_app_variant, ''));
begin
  if p_platform is null or p_platform not in ('ios', 'android')
    or char_length(v_token) not between 16 and 4096
    or char_length(v_hash) not between 16 and 128
    or char_length(v_variant) not between 1 and 32 then
    raise exception 'patient_push_invalid_request' using errcode = '22023';
  end if;
  -- O mesmo token em outro aparelho (troca de usuário) passa para quem registrou agora.
  delete from private.eva_patient_push_devices d
    where d.push_token = v_token and d.device_hash <> v_hash;
  -- Um aparelho tem uma linha só; se outra conta entrar nele, ela assume a linha.
  insert into private.eva_patient_push_devices
    (user_id, device_hash, platform, push_token, app_version, app_variant)
  values (v_user, v_hash, p_platform, v_token, v_version, v_variant)
  on conflict (device_hash) do update
    set user_id = excluded.user_id, push_token = excluded.push_token,
        platform = excluded.platform, app_version = excluded.app_version,
        app_variant = excluded.app_variant, last_seen_at = now();
  return jsonb_build_object('registered', true);
end; $$;
revoke all on function public.eva_patient_push_device_register(text, text, text, text, text)
  from public, anon, service_role;
grant execute on function public.eva_patient_push_device_register(text, text, text, text, text)
  to authenticated;

-- Desvincula o aparelho no logout. Só apaga a linha da própria conta (actor da sessão nativa).
create or replace function public.eva_patient_push_device_unregister(p_device_hash text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := private.eva_patient_privacy_actor();
  v_hash text := btrim(coalesce(p_device_hash, ''));
  v_count integer;
begin
  if char_length(v_hash) not between 16 and 128 then
    raise exception 'patient_push_invalid_request' using errcode = '22023';
  end if;
  delete from private.eva_patient_push_devices d
    where d.device_hash = v_hash and d.user_id = v_user;
  get diagnostics v_count = row_count;
  return jsonb_build_object('unregistered', v_count > 0);
end; $$;
revoke all on function public.eva_patient_push_device_unregister(text)
  from public, anon, service_role;
grant execute on function public.eva_patient_push_device_unregister(text) to authenticated;

-- ── Pedido de exclusão de conta ─────────────────────────────────────────────────────────
-- Usa submit_privacy_request('erasure'), que já é idempotente por chave. Nada é apagado aqui:
-- o fluxo interno de privacidade trata o pedido e respeita a retenção legal do prontuário.
create or replace function public.eva_patient_account_delete_request(p_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := private.eva_patient_privacy_actor();
  v_existing public.privacy_requests;
  v_row public.privacy_requests;
  v_reason text := nullif(left(btrim(coalesce(p_reason, '')), 500), '');
begin
  select * into v_existing from public.privacy_requests r
    where r.user_id = v_user and r.request_type = 'erasure'
      and r.idempotency_key = 'patient-account-delete'
      and r.status in ('requested', 'processing', 'blocked_legal_hold')
    order by r.requested_at desc limit 1;
  if v_existing.id is not null then
    v_row := v_existing;
  else
    v_row := public.submit_privacy_request(
      'erasure',
      jsonb_strip_nulls(jsonb_build_object('source', 'patient_account', 'reason', v_reason)),
      'patient-account-delete');
  end if;
  return jsonb_build_object(
    'requestId', v_row.id,
    'status', case when v_existing.id is not null then 'ALREADY_OPEN' else 'RECEIVED' end,
    'retentionNotice', 'Recebemos seu pedido de exclusão da conta. O prontuário e os registros de '
      || 'atendimento ficam guardados por 20 anos, como a lei exige para dados de saúde. '
      || 'Os demais dados pessoais serão anonimizados ou apagados quando o pedido for tratado, no '
      || 'prazo da Política de Privacidade. Sua conta segue ativa até lá. Você pode ser '
      || 'contatado para confirmar sua identidade.');
end; $$;
revoke all on function public.eva_patient_account_delete_request(text) from public, anon, service_role;
grant execute on function public.eva_patient_account_delete_request(text) to authenticated;

notify pgrst, 'reload schema';
commit;
