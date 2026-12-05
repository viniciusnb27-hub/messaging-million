# Rodando Localmente

1. Instale dependencias:

```bash
npm install
```

2. Configure `.env.local` com `ACADEMY_DATABASE_URL`, `CENTRAL_AUTH_URL` e `CENTRAL_PRODUCT_ID`.

3. Rode migrations:

```bash
npm run db:migrate
```

4. Inicie:

```bash
npm run dev
```

Sem Postgres configurado, as telas autenticadas exibem estados vazios ou erro operacional; dados de aluno, lead, CRM, quiz e simulação não são inventados.
