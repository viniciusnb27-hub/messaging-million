// Credential retrieval moved into the authenticated `device-register` function.
// Keep this endpoint as an explicit denial so stale browser clients cannot obtain
// instance tokens while they are upgraded.
Deno.serve(() =>
  Response.json(
    {
      error: {
        code: "deprecated_endpoint",
        message: "Use device-register para cadastrar a instância.",
      },
    },
    { status: 410 },
  ),
);
