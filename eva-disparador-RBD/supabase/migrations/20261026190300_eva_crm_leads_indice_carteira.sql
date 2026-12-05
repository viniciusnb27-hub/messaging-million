-- G4 / VEN-08: a carteira em /crm/clientes passa a paginar por cursor
-- (order by updated_at desc, id desc) em vez de "250 mais recentes", sem
-- contagem exata. O vendedor lê só a própria carteira e usa o índice que já
-- existe, crm_leads_empresa_assignee_idx (empresa_id, assigned_seller_id,
-- updated_at desc). Para quem lê a empresa inteira (Diretoria, gestor),
-- este índice cobre o filtro e o desempate por id do cursor.
-- Só aditiva: nenhum dado, policy, GRANT ou função muda.
create index if not exists crm_leads_empresa_updated_id_idx
  on public.crm_leads (empresa_id, updated_at desc, id desc);
