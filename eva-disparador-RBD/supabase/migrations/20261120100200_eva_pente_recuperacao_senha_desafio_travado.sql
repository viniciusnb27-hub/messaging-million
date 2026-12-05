-- Pente fino (próximo lote), auth: a recuperação de senha do paciente não devolve desafio travado.
--
-- Achado (pente-fino-20261109): desde 20261026480200, com desafio ativo, eva_patient_password_recovery_start
-- devolve o mesmo desafio. Quem sabe o telefone pede a recuperação, erra o código 5 vezes e o desafio
-- fica ISSUED com verification_attempts = 5: o verify só o revoga na 6ª chamada. Até expirar (10 min),
-- todo pedido do dono recebe esse desafio morto, e o código novo nunca chega.
--
-- O que muda: o reaproveitamento só vale para desafio com tentativas sobrando (< 5). Desafio ativo e
-- travado é revogado na hora e o pedido segue as mesmas regras de antes para nascer um novo: limite
-- de 3 por telefone e 10 por IP por hora, código só para o WhatsApp do dono. Nenhum outro trecho muda.
-- Recriada igual à de 20261026480200 fora esse trecho.
-- SECURITY DEFINER (justificativa): mesma da 20260922162136. Lê identidade, auth.users e os
-- desafios no schema private; só a service role executa (confere auth.role()).
begin;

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
  -- 20261120100200: desafio ativo que já gastou as 5 tentativas não serve a ninguém. Revoga e
  -- deixa nascer outro pelas regras de limite abaixo.
  update private.eva_patient_password_recovery_challenges x set status='REVOKED',updated_at=now()
   where x.phone=v_auth_phone and x.status='ISSUED' and x.expires_at>now() and x.verification_attempts>=5;
  -- Revisão 25/10, item 20: com um desafio ativo, devolve o mesmo desafio em vez de um id
  -- falso. Antes, quem soubesse o telefone pedia a recuperação antes do dono e o dono ficava
  -- 10 minutos com um desafio que nunca fecha. O código continua indo só para o WhatsApp do
  -- dono, e o desafio segue limitado a 5 tentativas.
  select x.id into cid from private.eva_patient_password_recovery_challenges x
   where x.phone=v_auth_phone and x.status='ISSUED' and x.expires_at>now() and x.verification_attempts<5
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
