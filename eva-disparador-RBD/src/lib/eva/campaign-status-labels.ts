/** Campaign status as the owner reads it; the database keeps the English codes. */
export const CAMPAIGN_STATUS_LABELS: Record<string, string> = {
  pending: "Pendente",
  draft: "Rascunho",
  scheduled: "Agendada",
  running: "Em execução",
  paused: "Pausada",
  completed: "Concluída",
  cancelled: "Cancelada",
  cancelling: "Cancelando",
  error: "Com erro",
};
