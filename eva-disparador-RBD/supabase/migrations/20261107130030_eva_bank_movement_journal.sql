-- Diário durável dos movimentos bancários: a porta de diário do adapter, genérica por provedor.
--
-- A regra que este diário garante é a de banking-provider.ts: chave de idempotência já usada nunca
-- reenvia dinheiro. O adapter faz claim antes de enviar e settle depois do resultado.
--
-- O que entra (só aditivo):
-- * private.eva_bank_movement_journal: uma linha por chave, com escopo na conexão (empresa, provedor e
--   ambiente, os campos de BankingConnection). Guarda o hash do pedido, nunca a chave Pix.
-- * public.eva_bank_movement_claim: atômico. Só um chamador recebe CLAIMED; os outros recebem EXISTING
--   com o hash e o resultado, se houver. O adapter compara o hash e recusa pedido diferente.
-- * public.eva_bank_movement_settle: grava o resultado. UNKNOWN não entra, porque a incerteza se
--   resolve pelo extrato; sem resultado guardado, a chave continua gasta.
--
-- O movimento é guardado sem `raw`: a resposta do provedor pode repetir a chave Pix do destino, e o
-- diário não pode guardá-la. Quem repete a chave recebe `raw` vazio.
-- `amountCents` chega como texto, porque bigint não cabe em número de JSON.
--
-- claim exige eva.bank_payouts ligada na empresa: flag desligada não libera envio. settle não olha a
-- flag, porque o dinheiro já andou e o resultado precisa ficar guardado.
-- SECURITY DEFINER (justificativa): a tabela é privada com RLS forçada e sem GRANT nenhum; as duas RPCs
-- são o único acesso e o GRANT é só de service_role. search_path vazio e nomes qualificados.
-- Rollback: forward-fix (desligar a flag; o diário fica como trilha).
begin;

create table private.eva_bank_movement_journal (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  provider text not null check (provider ~ '^[a-z][a-z0-9_]{1,30}$'),
  environment text not null check (environment in ('sandbox', 'production')),
  idempotency_key text not null check (idempotency_key ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  fingerprint text not null check (fingerprint ~ '^[0-9a-f]{64}$'),
  movement_status text check (movement_status in ('PROCESSING', 'COMPLETED', 'REVERSED', 'REJECTED')),
  external_id text check (external_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  movement jsonb,
  claimed_at timestamptz not null default clock_timestamp(),
  settled_at timestamptz,
  unique (empresa_id, provider, environment, idempotency_key),
  constraint eva_bank_movement_journal_settled_shape check (
    (movement_status is null) = (movement is null)
    and (movement_status is null) = (settled_at is null)
  )
);
create index eva_bank_movement_journal_unsettled_idx
  on private.eva_bank_movement_journal(claimed_at)
  where movement_status is null;

alter table private.eva_bank_movement_journal enable row level security;
alter table private.eva_bank_movement_journal force row level security;
create policy eva_bank_movement_journal_deny on private.eva_bank_movement_journal
  for all to authenticated, anon using (false) with check (false);
revoke all on table private.eva_bank_movement_journal from public, anon, authenticated, service_role;

-- Apagar uma linha liberaria a chave para um segundo envio.
create function private.eva_bank_movement_journal_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'bank_movement_journal_append_only' using errcode = '55000';
  end if;
  if (new.empresa_id, new.provider, new.environment, new.idempotency_key, new.fingerprint, new.claimed_at)
     is distinct from
     (old.empresa_id, old.provider, old.environment, old.idempotency_key, old.fingerprint, old.claimed_at) then
    raise exception 'bank_movement_journal_append_only' using errcode = '55000';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_bank_movement_journal_guard() from public, anon, authenticated, service_role;
create trigger eva_bank_movement_journal_guard
  before update or delete on private.eva_bank_movement_journal
  for each row execute function private.eva_bank_movement_journal_guard();

create function public.eva_bank_movement_claim(
  p_empresa_id uuid,
  p_provider text,
  p_environment text,
  p_idempotency_key text,
  p_fingerprint text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed uuid;
  v_row private.eva_bank_movement_journal;
begin
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    raise exception 'bank_payouts_disabled' using errcode = '55000';
  end if;
  -- ON CONFLICT espera a transação concorrente: nunca saem dois CLAIMED para a mesma chave.
  insert into private.eva_bank_movement_journal(empresa_id, provider, environment, idempotency_key, fingerprint)
  values (p_empresa_id, p_provider, p_environment, p_idempotency_key, p_fingerprint)
  on conflict (empresa_id, provider, environment, idempotency_key) do nothing
  returning id into v_claimed;
  if v_claimed is not null then
    return jsonb_build_object('state', 'CLAIMED');
  end if;

  select * into v_row
    from private.eva_bank_movement_journal j
   where j.empresa_id = p_empresa_id
     and j.provider = p_provider
     and j.environment = p_environment
     and j.idempotency_key = p_idempotency_key;
  return jsonb_strip_nulls(jsonb_build_object(
    'state', 'EXISTING',
    'fingerprint', v_row.fingerprint,
    'movement', v_row.movement
  ));
end;
$$;
revoke all on function public.eva_bank_movement_claim(uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_bank_movement_claim(uuid, text, text, text, text) to service_role;

create function public.eva_bank_movement_settle(
  p_empresa_id uuid,
  p_provider text,
  p_environment text,
  p_idempotency_key text,
  p_movement jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row private.eva_bank_movement_journal;
  v_status text := p_movement ->> 'status';
  v_movement jsonb := coalesce(p_movement, '{}'::jsonb) || jsonb_build_object('raw', '{}'::jsonb);
begin
  if v_status is null or v_status not in ('PROCESSING', 'COMPLETED', 'REVERSED', 'REJECTED') then
    raise exception 'bank_movement_status_invalid' using errcode = '22023';
  end if;
  if p_movement ->> 'idempotencyKey' is distinct from p_idempotency_key then
    raise exception 'bank_movement_key_mismatch' using errcode = '22023';
  end if;

  select * into v_row
    from private.eva_bank_movement_journal j
   where j.empresa_id = p_empresa_id
     and j.provider = p_provider
     and j.environment = p_environment
     and j.idempotency_key = p_idempotency_key
   for update;
  if v_row.id is null then
    raise exception 'bank_movement_not_claimed' using errcode = 'P0002';
  end if;
  if v_row.movement_status = v_status then
    return jsonb_build_object('settled', false, 'status', v_status);
  end if;
  -- PROCESSING ainda pode terminar; COMPLETED só pode ser estornado; o resto é definitivo.
  if v_row.movement_status is not null and not (
    v_row.movement_status = 'PROCESSING'
    or (v_row.movement_status = 'COMPLETED' and v_status = 'REVERSED')
  ) then
    raise exception 'bank_movement_already_settled' using errcode = '55000';
  end if;

  update private.eva_bank_movement_journal
     set movement_status = v_status,
         external_id = coalesce(p_movement ->> 'externalId', external_id),
         movement = v_movement,
         settled_at = clock_timestamp()
   where id = v_row.id;
  return jsonb_build_object('settled', true, 'status', v_status);
end;
$$;
revoke all on function public.eva_bank_movement_settle(uuid, text, text, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_bank_movement_settle(uuid, text, text, text, jsonb) to service_role;

comment on table private.eva_bank_movement_journal is
  'Diário de movimentos bancários por conexão. Chave gasta nunca reenvia. Guarda hash do pedido, nunca chave Pix.';

commit;
