// Função desativada (decisão do dono de 26/10, item 7). Existia só em produção, sem código no
// repositório e sem chamador (repositório, agendador e logs). Fica publicada respondendo 410,
// no padrão de uazapi-get-instance-token, para que um cliente antigo receba uma recusa clara.
// Não lê corpo, cabeçalho, segredo nem banco.
Deno.serve(() =>
  Response.json(
    { error: { code: "function_disabled", message: "Função desativada." } },
    { status: 410, headers: { "cache-control": "no-store" } },
  ),
);
