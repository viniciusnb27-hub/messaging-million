-- eva_seg_recuperacao_senha_paciente_20261026: revisão de segurança de 25/10 (Fable), item 20.
-- Só aditivo/compensatório; nenhum dado muda.
--
-- * public.eva_patient_password_recovery_aliases (nova): a Edge eva-patient-password-recovery
--   confere a senha nova contra CPF, telefone e e-mail ANTES de gastar o código. Antes o
--   verify queimava o código e só depois a senha era recusada; o paciente perdia o código.
--   Não muda estado, não confere OTP e só a service role executa; os apelidos ficam na Edge.
-- * public.eva_patient_password_recovery_start: com desafio ativo, devolve o mesmo desafio
--   (ver o comentário no corpo). Recriada igual à de 20260922162136 fora esse trecho.
begin;

-- SECURITY DEFINER (justificativa): lê private.eva_patient_password_recovery_challenges e
-- eva_identity_profiles, fora do alcance da service role pelo PostgREST; confere auth.role().
create or replace function public.eva_patient_password_recovery_aliases(p_recovery_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  c private.eva_patient_password_recovery_challenges;
  p public.eva_identity_profiles;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_password_recovery_aliases_denied' using errcode = '42501';
  end if;
  select * into c from private.eva_patient_password_recovery_challenges
   where id = p_recovery_id and status = 'ISSUED' and expires_at > now()
     and verification_attempts < 5 and otp_sha256 is not null;
  if not found then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  select * into p from public.eva_identity_profiles where user_id = c.user_id and status = 'active';
  if not found then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  return jsonb_build_object('outcome', 'AVAILABLE',
    'aliases', jsonb_build_array(p.cpf_digits, c.phone, p.email));
end;
$$;
revoke all on function public.eva_patient_password_recovery_aliases(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_patient_password_recovery_aliases(uuid) to service_role;

-- SECURITY DEFINER (justificativa): mesma da 20260922162136. Lê identidade, auth.users e os
-- desafios no schema private; só a service role executa (confere auth.role()).
create or replace function public.eva_patient_password_recovery_start(p_identifier text,p_request_ip_hash text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v text:=lower(btrim(coalesce(p_identifier,''))); d text:=regexp_replace(v,'[^0-9]','','g'); p public.eva_identity_profiles; l public.crm_leads; n integer; cid uuid; v_auth_phone text; v_lead_count integer; v_device_id uuid;
begin
  if auth.role() is distinct from 'service_role' or p_request_ip_hash is null or p_request_ip_hash !~ '^[0-9a-f]{64}$' then raise exception 'patient_password_recovery_start_denied' using errcode='42501'; end if;
  if position('@' in v)>1 then select count(*) into n from public.eva_identity_profiles where lower(email)=v; select * into p from public.eva_identity_profiles where lower(email)=v limit 1;
  else select count(*) into n from public.eva_identity_profiles x where x.cpf_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d; select * into p from public.eva_identity_profiles x where x.cpf_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d limit 1; end if;
  select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') into v_auth_phone from auth.users u where u.id=p.user_id and u.phone_confirmed_at is not null and coalesce(u.banned_until,now()-interval '1 second')<now();
  if n<>1 or p.status<>'active' or v_auth_phone is null or v_auth_phone<>regexp_replace(coalesce(p.phone,''),'[^0-9]','','g') then return jsonb_build_object('outcome','ACCEPTED'); end if;
  perform pg_advisory_xact_lock(hashtextextended('patient-password-recovery:phone:'||v_auth_phone,0));
  perform pg_advisory_xact_lock(hashtextextended('patient-password-recovery:ip:'||p_request_ip_hash,0));
  select count(*) into v_lead_count from public.crm_leads where regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=v_auth_phone;
  if v_lead_count<>1 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  select * into l from public.crm_leads where regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=v_auth_phone limit 1;
  select private.eva_patient_password_recovery_select_active_receptive_device(l.empresa_id) into v_device_id;
  if v_device_id is null then return jsonb_build_object('outcome','ACCEPTED'); end if;
  -- Revisão 25/10, item 20: com um desafio ativo, devolve o mesmo desafio em vez de um id
  -- falso. Antes, quem soubesse o telefone pedia a recuperação antes do dono e o dono ficava
  -- 10 minutos com um desafio que nunca fecha. O código continua indo só para o WhatsApp do
  -- dono, e o desafio segue limitado a 5 tentativas.
  select x.id into cid from private.eva_patient_password_recovery_challenges x
   where x.phone=v_auth_phone and x.status='ISSUED' and x.expires_at>now()
   order by x.created_at desc limit 1;
  if cid is not null then return jsonb_build_object('outcome','ACCEPTED','challengeId',cid); end if;
  if exists(select 1 from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.status='PASSWORD_UPDATE_CLAIMED' and x.expires_at>now()) then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.created_at>now()-interval '1 hour')>=3 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.request_ip_hash=p_request_ip_hash and x.created_at>now()-interval '1 hour')>=10 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  insert into private.eva_patient_password_recovery_challenges(user_id,empresa_id,device_id,phone,expires_at,request_ip_hash) values(p.user_id,l.empresa_id,v_device_id,v_auth_phone,now()+interval '10 minutes',p_request_ip_hash) returning id into cid;
  return jsonb_build_object('outcome','ACCEPTED','challengeId',cid);
end; $$;
revoke all on function public.eva_patient_password_recovery_start(text,text) from public,anon,authenticated;
grant execute on function public.eva_patient_password_recovery_start(text,text) to service_role;

commit;
