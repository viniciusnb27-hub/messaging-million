-- Checagem de WhatsApp no momento do envio (opção 3, aprovada pelo dono em 09/11/2026).
-- Contrato: eva-contratos/campanha-segmentos.md, seção "Adendo 09/11", parte "Banco". Só aditiva;
-- não envia mensagem, não liga flag nem provedor. Quem consulta a UAZAPI é o processador (Frente B2).
--   1. blast_contacts ganha whatsapp_check (pending, ok, missing, error), whatsapp_checked_at e o
--      contador whatsapp_check_attempts (máximo de 3 falhas de checagem);
--   2. a importação da Base aceita linha ainda não checada só com p_filters ->> 'whatsapp_check' =
--      'on_send' (e com segmento); sem o filtro, a regra antiga (só whatsapp_confirmado) continua;
--   3. public.eva_blast_contact_whatsapp_result grava o resultado da checagem (só service_role);
--   4. eva_campaign_live ganha noWhatsapp em totals e em segments[].
-- Fila: contato sem WhatsApp vira cancelled, e claim_blast_contacts e eva_queue_enqueue_next_blast_contact
-- só pegam pending/processing; não precisam de filtro novo. progress do segmento já conta cancelled
-- como concluído (total - pending - processing), então missing entra como concluído.
-- As funções já instaladas partem da definição em produção: se um trecho esperado não existir, a
-- migration falha em vez de publicar pela metade.

begin;

-- 1. Colunas ------------------------------------------------------------------------------------

alter table public.blast_contacts add column if not exists whatsapp_check text;
alter table public.blast_contacts add column if not exists whatsapp_checked_at timestamptz;
alter table public.blast_contacts
  add column if not exists whatsapp_check_attempts smallint not null default 0;

alter table public.blast_contacts drop constraint if exists blast_contacts_whatsapp_check_valid;
alter table public.blast_contacts add constraint blast_contacts_whatsapp_check_valid
  check (whatsapp_check is null or whatsapp_check in ('pending', 'ok', 'missing', 'error'));

comment on column public.blast_contacts.whatsapp_check is
  'Checagem de WhatsApp no envio: pending (a checar), ok, missing (sem WhatsApp, cancelado), error (falha, tenta de novo). Nulo = contato de antes da checagem no envio (já confirmado pelo Cofre).';

-- authenticated tem UPDATE na tabela inteira de blast_contacts (com campaigns:manage), então o
-- resultado da checagem só muda por service_role ou pelo banco: sessão postgres/superusuário ou
-- função SECURITY DEFINER do postgres (eva_blast_contact_whatsapp_result e o wrapper da importação;
-- aí current_user é o dono). Só UPDATE: a importação grava as colunas no INSERT.
-- SECURITY INVOKER de propósito: current_user precisa ser quem chama, não o dono da função.
create or replace function private.eva_blast_contacts_whatsapp_check_guard()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_claims text := pg_catalog.current_setting('request.jwt.claims', true);
  v_role text := coalesce(nullif(v_claims, '')::jsonb ->> 'role', '');
begin
  if new.whatsapp_check is not distinct from old.whatsapp_check
     and new.whatsapp_checked_at is not distinct from old.whatsapp_checked_at
     and new.whatsapp_check_attempts is not distinct from old.whatsapp_check_attempts then
    return new;
  end if;
  if v_role = 'service_role'
     or current_user in ('postgres', 'supabase_admin')
     or exists (select 1 from pg_catalog.pg_roles r where r.rolname = current_user and r.rolsuper) then
    return new;
  end if;
  raise exception 'blast_contact_whatsapp_check_read_only' using errcode = '42501';
end $$;
revoke all on function private.eva_blast_contacts_whatsapp_check_guard()
  from public, anon, authenticated;

drop trigger if exists blast_contacts_whatsapp_check_guard on public.blast_contacts;
create trigger blast_contacts_whatsapp_check_guard
  before update on public.blast_contacts
  for each row execute function private.eva_blast_contacts_whatsapp_check_guard();

-- 2. Resultado da checagem ----------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): o processador (blast-processor e worker eva-queue) roda com
-- service role e precisa gravar o resultado e devolver/cancelar o contato numa só operação,
-- conferindo que ainda é dono do contato (status processing + claim_token). Execute só para
-- service_role; public, anon e authenticated não chamam.
create or replace function public.eva_blast_contact_whatsapp_result(
  p_contact_id uuid, p_result text, p_claim_token uuid
) returns void language plpgsql security definer set search_path = '' as $$
declare
  v_contact public.blast_contacts;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_contact_id is null or p_claim_token is null
     or p_result is null or p_result not in ('ok', 'missing', 'error') then
    raise exception 'blast_contact_whatsapp_invalid_request' using errcode = '22023';
  end if;

  select * into v_contact from public.blast_contacts
   where id = p_contact_id and status::text = 'processing' and claim_token = p_claim_token
   for update;
  if not found then
    raise exception 'blast_contact_claim_lost' using errcode = '55000';
  end if;

  if p_result = 'ok' then
    update public.blast_contacts
       set whatsapp_check = 'ok', whatsapp_checked_at = pg_catalog.now(),
           custom_vars = coalesce(custom_vars, '{}'::jsonb) || pg_catalog.jsonb_build_object('whatsapp', 'confirmado')
     where id = p_contact_id;
  elsif p_result = 'missing' then
    update public.blast_contacts
       set whatsapp_check = 'missing', whatsapp_checked_at = pg_catalog.now(),
           status = 'cancelled', error_message = 'sem_whatsapp',
           claimed_at = null, claim_token = null,
           queued_at = null, queue_message_id = null, queue_lane = null,
           custom_vars = coalesce(custom_vars, '{}'::jsonb) || pg_catalog.jsonb_build_object('whatsapp', 'sem_whatsapp')
     where id = p_contact_id;
  elsif v_contact.whatsapp_check_attempts + 1 >= 3 then
    update public.blast_contacts
       set whatsapp_check = 'error', whatsapp_checked_at = pg_catalog.now(),
           whatsapp_check_attempts = whatsapp_check_attempts + 1,
           status = 'cancelled', error_message = 'checagem_falhou',
           claimed_at = null, claim_token = null,
           queued_at = null, queue_message_id = null, queue_lane = null
     where id = p_contact_id;
  else
    update public.blast_contacts
       set whatsapp_check = 'error', whatsapp_checked_at = pg_catalog.now(),
           whatsapp_check_attempts = whatsapp_check_attempts + 1,
           status = 'pending', next_attempt_at = pg_catalog.now() + interval '10 minutes',
           claimed_at = null, claim_token = null,
           queued_at = null, queue_message_id = null, queue_lane = null
     where id = p_contact_id;
  end if;
end $$;
revoke all on function public.eva_blast_contact_whatsapp_result(uuid, text, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_blast_contact_whatsapp_result(uuid, text, uuid) to service_role;

-- 3 e 4. Importação e painel, a partir da definição instalada ----------------------------------

do $$
declare
  v_def text;
  v_new text;
begin
  -- Importação: com whatsapp_check = on_send (e segmento), a linha não confirmada entra; o contato
  -- novo fica pending (custom_vars.whatsapp = a_checar) e o confirmado fica ok. Contato que já tinha
  -- resultado (ok ou missing) não volta para pending.
  v_def := pg_get_functiondef(
    'public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb)'::regprocedure);

  v_new := replace(v_def,
    $f$  v_res jsonb;
$f$,
    $f$  v_res jsonb;
  v_on_send boolean := coalesce(p_filters ->> 'whatsapp_check', '') = 'on_send';
$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: declaração do wrapper da importação não encontrada';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then$f$,
    $f$begin
  if v_on_send and nullif(btrim(coalesce(p_filters ->> 'segmento', '')), '') is null then
    raise exception 'campaign_audience_on_send_requires_segment' using errcode = '22023';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: início do wrapper da importação não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$where jsonb_typeof(e.v) = 'object' and e.v ->> 'whatsapp_confirmado' = 'true';$f$,
    $f$where jsonb_typeof(e.v) = 'object' and (e.v ->> 'whatsapp_confirmado' = 'true' or v_on_send);$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: filtro de confirmados da importação não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$     set custom_vars = coalesce(c.custom_vars, '{}'::jsonb) || jsonb_strip_nulls($f$,
    $f$     set whatsapp_check = case when c.whatsapp_check in ('ok', 'missing') then c.whatsapp_check
                               when r.confirmado then 'ok'
                               else coalesce(c.whatsapp_check, 'pending') end,
         whatsapp_checked_at = case when c.whatsapp_check in ('ok', 'missing') then c.whatsapp_checked_at
                                    when r.confirmado then now()
                                    else c.whatsapp_checked_at end,
         custom_vars = coalesce(c.custom_vars, '{}'::jsonb) || jsonb_strip_nulls($f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: update de custom_vars da importação não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$'whatsapp', 'confirmado',$f$,
    $f$'whatsapp', case when c.whatsapp_check = 'missing' then 'sem_whatsapp'
                                          when r.confirmado or c.whatsapp_check = 'ok' then 'confirmado'
                                          else 'a_checar' end,$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: marca de whatsapp da importação não encontrada';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$    from (select regexp_replace(coalesce(e.v ->> 'cnpj', ''), '\D', '', 'g') as cnpj,$f$,
    $f$    from (select regexp_replace(coalesce(e.v ->> 'cnpj', ''), '\D', '', 'g') as cnpj,
                 coalesce(e.v ->> 'whatsapp_confirmado', '') = 'true' as confirmado,$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: linhas do update da importação não encontradas';
  end if;
  execute v_new;

  -- Painel ao vivo: noWhatsapp em totals e em cada segmento.
  v_def := pg_get_functiondef('public.eva_campaign_live(uuid)'::regprocedure);

  v_new := replace(v_def,
    $f$    select contact.status::text as status, contact.sent_device_id, contact.sent_at,$f$,
    $f$    select contact.status::text as status, contact.sent_device_id, contact.sent_at,
      contact.whatsapp_check,$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: linhas de contato do eva_campaign_live não encontradas';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$      'optOut', count(*) filter (where opted_out),$f$,
    $f$      'optOut', count(*) filter (where opted_out),
      'noWhatsapp', count(*) filter (where whatsapp_check = 'missing'),$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: totals do eva_campaign_live não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$        'cancelled', n.cancelled,$f$,
    $f$        'cancelled', n.cancelled, 'noWhatsapp', n.no_whatsapp,$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: segments do eva_campaign_live não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$               (count(*) filter (where c.status::text = 'cancelled'))::integer as cancelled$f$,
    $f$               (count(*) filter (where c.status::text = 'cancelled'))::integer as cancelled,
               (count(*) filter (where c.whatsapp_check = 'missing'))::integer as no_whatsapp$f$);
  if v_new = v_def then
    raise exception 'eva_checagem_whatsapp_envio: contagem dos segments do eva_campaign_live não encontrada';
  end if;
  execute v_new;
end
$$;

notify pgrst, 'reload schema';
commit;
