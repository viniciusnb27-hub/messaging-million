// Lápide (auditoria de segurança A5 e plano V2 item V8, 14/11/2026). Existia só em produção, sem
// código no repositório e sem chamador (repositório, agendador, funções do banco e logs das
// Edges conferidos em 14/11). Fica publicada respondendo 410, no padrão de bridge-sync-user,
// para que um cliente antigo receba uma recusa clara. Não lê corpo, cabeçalho, segredo nem banco.
Deno.serve(() =>
  Response.json(
    { error: { code: "function_disabled", message: "Função desativada." } },
    { status: 410, headers: { "cache-control": "no-store" } },
  ),
);
