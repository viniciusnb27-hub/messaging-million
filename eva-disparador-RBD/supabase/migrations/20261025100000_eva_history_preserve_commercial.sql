-- Frente 1 (plano "Eva startup de vendas"): o historico comercial nao se apaga.
--
-- * A fila de revisao de retencao (private.retention_candidates) passa a ignorar
--   conversations e messages: qualquer candidato dessas tabelas nasce e
--   permanece 'skipped' (preservado). Dado sensivel segue a LGPD por
--   anonimizacao, nunca por exclusao do historico. As demais tabelas
--   (campanhas, agenda, blacklist, chip_warmups) seguem a politica anterior.
-- * Trava opcional contra DELETE direto em conversations/messages (inclui
--   cascata de agents/devices), atras da flag eva.history.block_hard_delete,
--   criada DESLIGADA. O dono liga quando quiser; service_role pode abrir
--   excecao auditada com set_config('eva.allow_history_delete','on',true).
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.history.block_hard_delete',false)
on conflict(flag_key) do nothing;

create or replace function private.eva_retention_preserve_commercial_history()
returns trigger
language plpgsql
set search_path = pg_catalog, public, private
as $$
begin
  if new.source_table in ('conversations','messages') then
    new.status := 'skipped';
    new.claim_token := null;
    new.claimed_at := null;
    new.processed_at := coalesce(new.processed_at, now());
    new.process_result := jsonb_build_object('preserved','commercial_history');
  end if;
  return new;
end;
$$;
revoke all on function private.eva_retention_preserve_commercial_history() from public,anon,authenticated;

drop trigger if exists retention_candidates_preserve_commercial_history on private.retention_candidates;
create trigger retention_candidates_preserve_commercial_history
  before insert or update on private.retention_candidates
  for each row execute function private.eva_retention_preserve_commercial_history();

update private.retention_candidates
set status = status
where source_table in ('conversations','messages')
  and status is distinct from 'skipped';

create or replace function private.eva_block_commercial_history_delete()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce((select d.enabled from private.eva_feature_flag_defaults d where d.flag_key='eva.history.block_hard_delete'),false)
     and coalesce(current_setting('eva.allow_history_delete',true),'off') <> 'on' then
    raise exception 'commercial_history_delete_blocked' using errcode='42501',
      hint='Historico comercial e permanente; anonimize em vez de apagar.';
  end if;
  return old;
end;
$$;
revoke all on function private.eva_block_commercial_history_delete() from public,anon,authenticated;

drop trigger if exists messages_block_history_delete on public.messages;
create trigger messages_block_history_delete
  before delete on public.messages
  for each row execute function private.eva_block_commercial_history_delete();

drop trigger if exists conversations_block_history_delete on public.conversations;
create trigger conversations_block_history_delete
  before delete on public.conversations
  for each row execute function private.eva_block_commercial_history_delete();

commit;
