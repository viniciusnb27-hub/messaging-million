# YATTA Academy - MobiMedical Sales Trainer

SaaS Next.js App Router para aprendizado, avalia??o, certifica??o e libera??o progressiva de leads para vendedores MobiMedical.

## Rodar

```bash
npm install
npm run db:migrate
npm run dev
```

Abra `http://localhost:3000/login`.

## Variaveis principais

```bash
ACADEMY_DATABASE_URL=postgres://yatta_academy:change_me_before_deploy@yatta-academy-postgres:5432/yatta_academy
ACADEMY_DB_SSL=false
CENTRAL_AUTH_URL=
CENTRAL_PRODUCT_ID=yatta_academy
OPENAI_API_KEY=
OPENAI_MODEL=gpt-5.5
```

O GestorUsuarios e o Postgres do Academy sao fontes obrigatorias em producao. O Academy nao armazena senha.

## Scripts

```bash
npm run db:migrate
npm run lint
npm run typecheck
npm test
npm run build
```

## Estrutura

- `src/app`: rotas publicas, autenticadas, admin e APIs.
- `src/components/yatta`: shell, componentes premium e views.
- `src/lib/repositories`: acesso server-only ao Postgres.
- `src/lib/data`: catalogo oficial usado para seed idempotente.
- `src/lib/rules`: score, compliance, lead access, CRM e penalidades.
- `src/lib/ai`: prompts, schemas Zod e servicos AI SDK.
- `supabase/migrations`: migrations SQL usadas pelo PostgreSQL do projeto (inclui VPS), mesmo com o nome legado.

Para rodar as migrations no VPS:

```bash
export ACADEMY_DATABASE_URL=postgres://usuario:senha@host:5432/yatta_academy
npm run db:migrate
```
