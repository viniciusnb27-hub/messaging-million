-- Pré-cadastro do site → cadastro no portal (28/10): passagem de uso único emitida pela EVA.
--
-- O site manda o pré-cadastro para a Edge crm-inbound-lead. Quando o corpo traz
-- portal_handoff: true e o lead é de pessoa (não empresa) de uma empresa com o portal da
-- MobiMedical, a Edge sorteia um token de 32 bytes, grava aqui só o SHA-256 dele e devolve o
-- token ao site, que abre o portal em /login?cadastro=1#h=<token>. O portal troca o token,
-- pelo BFF do paciente, pelo nome e pelo celular que a própria pessoa acabou de digitar no
-- site, e o cadastro começa preenchido no passo do CPF. Nada mais muda: o celular continua
-- confirmado só pelo código do WhatsApp do cadastro, como hoje.
--
-- * private.eva_portal_handoffs: hash do token (nunca o token), empresa, lead, o nome e o
--   telefone canônico (55 + DDD + 9 dígitos) desta entrada do site, criação, validade de
--   30 minutos, uso, revogação e tentativas. Nome e telefone saem da linha no uso, na
--   revogação e 1 hora depois do vencimento; a linha inteira sai depois de 30 dias.
-- * private.eva_portal_handoff_redeem_budgets: limite por IP (hash HMAC do BFF) das trocas,
--   30 a cada 10 minutos; a janela parada há mais de 1 dia é apagada.
-- * private.eva_portal_handoff_purge: limpeza limitada (até 200 linhas de cada tipo por
--   chamada), rodada por quem emite e por quem troca, sem agendamento novo.
-- * public.eva_portal_handoff_issue: só o service role. Uma passagem viva por lead (a nova
--   revoga as anteriores). Lead de outra empresa ou empresa sem o portal: nada é emitido.
-- * public.eva_portal_handoff_redeem: só o service role. Uso único, dentro da validade, no
--   máximo 5 tentativas por token, procura pelo hash. Devolve só fullName e phone; token
--   errado, vencido, usado, revogado ou limite de IP: objeto vazio, sem dizer o motivo.
--
-- Nenhum flag novo: nada acontece até o site pedir (portal_handoff: true). Sem provedor,
-- mensagem, cobrança ou segredo.
--
-- SECURITY DEFINER (justificativa): as duas tabelas são private (RLS ligada, policy que nega
-- tudo, nenhum GRANT); as duas RPCs exigem o service role (auth.role()) e só ele tem EXECUTE.
begin;

create table private.eva_portal_handoffs (
  id uuid primary key default gen_random_uuid(),
  token_sha256 text not null unique check (token_sha256 ~ '^[0-9a-f]{64}$'),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  display_name text check (display_name is null or char_length(display_name) between 3 and 160),
  phone text check (phone is null or phone ~ '^55[1-9]{2}9[0-9]{8}$'),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  redeemed_at timestamptz,
  revoked_at timestamptz,
  scrubbed_at timestamptz,
  redeem_attempts integer not null default 0 check (redeem_attempts between 0 and 5),
  check (expires_at > created_at and expires_at <= created_at + interval '30 minutes'),
  check ((scrubbed_at is null and display_name is not null and phone is not null)
      or (scrubbed_at is not null and display_name is null and phone is null)),
  check (redeemed_at is null or scrubbed_at is not null),
  check (revoked_at is null or scrubbed_at is not null)
);
create index eva_portal_handoffs_lead_idx on private.eva_portal_handoffs(lead_id) where scrubbed_at is null;
create index eva_portal_handoffs_expires_idx on private.eva_portal_handoffs(expires_at) where scrubbed_at is null;
alter table private.eva_portal_handoffs enable row level security;
create policy eva_portal_handoffs_no_direct_access on private.eva_portal_handoffs
  as restrictive for all to public using (false) with check (false);
revoke all on private.eva_portal_handoffs from public, anon, authenticated, service_role;

create table private.eva_portal_handoff_redeem_budgets (
  ip_hash text primary key check (ip_hash ~ '^[0-9a-f]{64}$'),
  window_started_at timestamptz not null default clock_timestamp(),
  request_count integer not null default 0 check (request_count between 0 and 31),
  updated_at timestamptz not null default clock_timestamp()
);
alter table private.eva_portal_handoff_redeem_budgets enable row level security;
create policy eva_portal_handoff_redeem_budgets_no_direct_access on private.eva_portal_handoff_redeem_budgets
  as restrictive for all to public using (false) with check (false);
revoke all on private.eva_portal_handoff_redeem_budgets from public, anon, authenticated, service_role;

-- Limpeza LGPD limitada, chamada pelas duas RPCs abaixo (que já rodam como dono das tabelas).
-- Sem EXECUTE para nenhum papel da API.
create function private.eva_portal_handoff_purge()
returns void language plpgsql volatile set search_path = '' as $$
declare v_now timestamptz := clock_timestamp();
begin
  -- Vencida há mais de 1 hora: nome e telefone saem da linha.
  update private.eva_portal_handoffs h
     set scrubbed_at = v_now, display_name = null, phone = null
   where h.id in (select x.id from private.eva_portal_handoffs x
     where x.scrubbed_at is null and x.expires_at < v_now - interval '1 hour'
     order by x.expires_at limit 200 for update skip locked);
  -- Depois de 30 dias nem o hash fica.
  delete from private.eva_portal_handoffs h
   where h.id in (select x.id from private.eva_portal_handoffs x
     where x.created_at < v_now - interval '30 days'
     order by x.created_at limit 200 for update skip locked);
  -- Limite por IP parado há mais de 1 dia.
  delete from private.eva_portal_handoff_redeem_budgets b
   where b.ip_hash in (select x.ip_hash from private.eva_portal_handoff_redeem_budgets x
     where x.updated_at < v_now - interval '1 day'
     order by x.updated_at limit 200 for update skip locked);
end;
$$;
revoke all on function private.eva_portal_handoff_purge() from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava em private.eva_portal_handoffs; só o service role
-- da Edge crm-inbound-lead executa, e a função confere a empresa do lead e o portal.
create function public.eva_portal_handoff_issue(
  p_empresa_id uuid, p_lead_id uuid, p_token_sha256 text, p_display_name text, p_phone text
) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text := regexp_replace(btrim(coalesce(p_display_name, '')), '\s+', ' ', 'g');
  v_phone text := coalesce(p_phone, '');
  v_now timestamptz := clock_timestamp();
  v_expires timestamptz;
begin
  v_expires := v_now + interval '30 minutes';
  if auth.role() is distinct from 'service_role' then
    raise exception 'portal_handoff_denied' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_lead_id is null
    or coalesce(p_token_sha256, '') !~ '^[0-9a-f]{64}$'
    or char_length(v_name) not between 3 and 160
    or v_phone !~ '^55[1-9]{2}9[0-9]{8}$' then
    return jsonb_build_object('issued', false, 'reason', 'INVALID_INPUT');
  end if;
  if not exists (select 1 from public.crm_leads l where l.id = p_lead_id and l.empresa_id = p_empresa_id)
    or not exists (select 1 from public.eva_clinic_product_config c
      where c.empresa_id = p_empresa_id and c.provider_key = 'MOBIMEDICAL' and c.enabled) then
    return jsonb_build_object('issued', false, 'reason', 'NOT_ELIGIBLE');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-portal-handoff:' || p_lead_id::text, 0));
  -- Uma passagem viva por lead: a nova revoga as anteriores (e apaga nome e telefone delas).
  update private.eva_portal_handoffs
     set revoked_at = v_now, scrubbed_at = v_now, display_name = null, phone = null
   where lead_id = p_lead_id and scrubbed_at is null;
  perform private.eva_portal_handoff_purge();
  insert into private.eva_portal_handoffs(token_sha256, empresa_id, lead_id, display_name, phone, created_at, expires_at)
  values (p_token_sha256, p_empresa_id, p_lead_id, v_name, v_phone, v_now, v_expires);
  return jsonb_build_object('issued', true, 'expiresAt', v_expires);
end;
$$;
revoke all on function public.eva_portal_handoff_issue(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_portal_handoff_issue(uuid, uuid, text, text, text) to service_role;

-- SECURITY DEFINER (justificativa): lê e marca private.eva_portal_handoffs e o limite por IP;
-- só o service role do BFF do paciente executa. A resposta é só nome e telefone, ou vazia.
create function public.eva_portal_handoff_redeem(p_token_sha256 text, p_ip_hash text)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  h private.eva_portal_handoffs;
  v_count integer;
  v_now timestamptz := clock_timestamp();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'portal_handoff_denied' using errcode = '42501';
  end if;
  if coalesce(p_ip_hash, '') !~ '^[0-9a-f]{64}$' or coalesce(p_token_sha256, '') !~ '^[0-9a-f]{64}$' then
    return '{}'::jsonb;
  end if;
  perform private.eva_portal_handoff_purge();
  insert into private.eva_portal_handoff_redeem_budgets as b(ip_hash, window_started_at, request_count, updated_at)
  values (p_ip_hash, v_now, 1, v_now)
  on conflict (ip_hash) do update
    set window_started_at = case when b.window_started_at <= v_now - interval '10 minutes' then v_now
          else b.window_started_at end,
        request_count = case when b.window_started_at <= v_now - interval '10 minutes' then 1
          else least(b.request_count + 1, 31) end,
        updated_at = v_now
  returning request_count into v_count;
  if v_count > 30 then return '{}'::jsonb; end if;

  select * into h from private.eva_portal_handoffs where token_sha256 = p_token_sha256 for update;
  if h.id is null then return '{}'::jsonb; end if;
  if h.redeem_attempts >= 5 or h.scrubbed_at is not null or h.redeemed_at is not null
    or h.revoked_at is not null or h.expires_at <= v_now then
    update private.eva_portal_handoffs set redeem_attempts = least(redeem_attempts + 1, 5) where id = h.id;
    return '{}'::jsonb;
  end if;
  update private.eva_portal_handoffs
     set redeem_attempts = least(redeem_attempts + 1, 5), redeemed_at = v_now, scrubbed_at = v_now,
         display_name = null, phone = null
   where id = h.id;
  return jsonb_build_object('fullName', h.display_name, 'phone', h.phone);
end;
$$;
revoke all on function public.eva_portal_handoff_redeem(text, text) from public, anon, authenticated;
grant execute on function public.eva_portal_handoff_redeem(text, text) to service_role;

notify pgrst, 'reload schema';
commit;
