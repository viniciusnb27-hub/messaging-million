# Segurança e Privacidade

- Rotas usam sessão Academy, validação de origem, Zod e rate limit compartilhado.
- A posse da sessão é validada por `seller_id` em toda leitura e mutação.
- Eventos usam sequência e chave de idempotência para impedir duplicação por refresh ou retry.
- O cliente não envia score, XP, compliance ou transições calculadas; envia somente IDs e ações permitidas.
- Resposta livre tem limite de 600 caracteres, não é enviada para analytics e é processada por regra determinística.
- Ranking exige opt-in e não mostra score individual.
- Edição e publicação de missão exigem root admin e geram `admin_audit_logs`.
- Nenhum dado clínico individual é usado. Os casos são fictícios e os eventos guardam somente categorias operacionais.
