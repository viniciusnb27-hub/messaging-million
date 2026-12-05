// Lápide (aposentadoria do runtime do Éden, 16/11/2026). O runtime estava parado em produção
// (última sincronização em 01/09, última consulta em 26/10) e a v2 o remove. Fica publicada
// respondendo 410, no padrão de cofre-overview, para que um cliente antigo receba uma recusa clara.
// Não lê corpo, cabeçalho, segredo nem banco. As tabelas eva_eden_* ficam como estão.
Deno.serve(() =>
  Response.json(
    { error: { code: "function_disabled", message: "Função desativada." } },
    { status: 410, headers: { "cache-control": "no-store" } },
  ),
);
