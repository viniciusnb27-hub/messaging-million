-- Disparos: uma jornada por evento de contato e consultas pontuais no envio.
--
-- Problema 1 (achado da frente banco, produção 25/10): public.blast_contacts tinha DOIS
-- triggers AFTER INSERT OR UPDATE OF status gravando a mesma jornada:
--   * blast_contacts_track_journey -> private.track_blast_contact_state (fase Lovable; nunca
--     esteve em migration do repositório);
--   * crm_track_blast_contact_journey -> private.crm_track_blast_contact_journey (repositório,
--     20260719174750; guarda a variante da mensagem e a tentativa).
-- Os dois chamam private.crm_enqueue_campaign_journey com o mesmo evento, mas com sufixos de
-- chave diferentes (status x tentativa), então entram duas linhas em crm_campaign_lead_journey
-- e duas em private.crm_campaign_lead_sync_outbox (o ERP recebe o evento em dobro). Em
-- produção: 187 jornadas para 169 contatos, 82 pares duplicados. Num disparo de 60 mil
-- contatos isso dobra a escrita no pior momento e os painéis de conversão contam em dobro.
--
-- O que muda: só o trigger antigo é removido. A função private.track_blast_contact_state fica
-- (marcada obsoleta; apagar depois de 90 dias). As linhas duplicadas antigas não são tocadas:
-- podem já ter ido ao ERP e a decisão é do CRM.
--
-- Problema 2 (frente escala): a cada envio o blast-processor lia a blacklist inteira do dono e
-- até 2.000 contatos já enviados. O processor passa a consultar pelo número; estes índices
-- sustentam as duas consultas pontuais. Aditivo e idempotente.
--
-- Não mexe em provedor, fila, financeiro, segredo nem Edge Function.

begin;

drop trigger if exists blast_contacts_track_journey on public.blast_contacts;

do $$
begin
  if to_regprocedure('private.track_blast_contact_state()') is not null then
    comment on function private.track_blast_contact_state() is
      'OBSOLETA desde 2026-10-26 (20261026600000): duplicava private.crm_track_blast_contact_journey. Sem trigger. Apagar depois de 2027-01-26.';
  end if;
end $$;

-- Blacklist: a tela aceita texto livre; o processor consulta pelas formas conhecidas do número.
create index if not exists blacklist_user_phone_idx
  on public.blacklist (user_id, phone);

-- Repetição dentro da campanha: busca por (campanha, telefone) em vez de varrer os enviados.
create index if not exists blast_contacts_campaign_phone_idx
  on public.blast_contacts (campaign_id, phone);

commit;
