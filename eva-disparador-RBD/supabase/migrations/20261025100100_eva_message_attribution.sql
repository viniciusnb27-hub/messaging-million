-- Frente 1: cada mensagem guarda quem a produziu.
-- Chip ja existe (messages.source_device_id, 20260905021928). Faltavam o agente
-- (a conversa pode trocar de agente) e a campanha de origem. Colunas anulaveis,
-- sem backfill pesado: agent_id e preenchido por trigger nas novas mensagens;
-- campaign_id vem do disparo (blast-processor).
begin;

alter table public.messages
  add column if not exists agent_id uuid references public.agents(id) on delete set null,
  add column if not exists campaign_id uuid references public.blast_campaigns(id) on delete set null;

create or replace function private.eva_message_fill_agent()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if new.agent_id is null then
    select c.agent_id into new.agent_id from public.conversations c where c.id = new.conversation_id;
  end if;
  return new;
end;
$$;
revoke all on function private.eva_message_fill_agent() from public,anon,authenticated;

drop trigger if exists messages_fill_agent on public.messages;
create trigger messages_fill_agent
  before insert on public.messages
  for each row execute function private.eva_message_fill_agent();

commit;
