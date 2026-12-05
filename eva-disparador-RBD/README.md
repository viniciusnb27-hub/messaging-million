# Eva

Sistema interno de vendas e gestão do Grupo Yatta: CRM com WhatsApp, financeiro, franquias e revendas, Academy, banco de leads, portal do paciente MobiMedical e Éden. Produto principal hoje: Telemedicina (MobiMedical); depois MobiPedidos e FreeMobi.

Stack: React 19, Vite, TanStack Start (casca, SSR e APIs em `src/routes`), react-router (telas, em `src/App.tsx`), Supabase, bun. Em produção roda em Docker numa VPS (Traefik e Caddy).

## Comece por aqui

1. [`AGENTS.md`](AGENTS.md): regras de trabalho e regras de produção (não negociáveis).
2. [`docs/ESTADO-ATUAL.md`](docs/ESTADO-ATUAL.md): o que está em produção, o que está em andamento e o que espera o dono. Leia antes de agir.
3. [`docs/PADRAO-EVA.md`](docs/PADRAO-EVA.md): padrão de telas, banco, flags e textos. O CI trava código novo fora dele.
4. [Manual da Eva](docs/manual/00-comece-aqui.md): o negócio e a operação em linguagem simples.

## Onde fica cada coisa

| O quê                  | Onde                                                                          |
| ---------------------- | ----------------------------------------------------------------------------- |
| Telas (atuais)         | `src/pages/v11`; legado em `src/pages`. Não duplique tela                     |
| Menu                   | `src/components/eva/nav.ts`                                                   |
| Rotas de tela          | `src/App.tsx`, `src/lib/eva/v11/planned-routes.tsx`, `modules.ts`             |
| APIs e SSR             | `src/routes`                                                                  |
| Banco                  | `supabase/migrations`                                                         |
| Edge Functions         | `supabase/functions`                                                          |
| Worker da fila         | `workers/eva-queue`                                                           |
| Deploy                 | `.github/workflows/deploy-production.yml`, `scripts/deploy-production-vps.sh` |
| Escopo de cada trem    | `docs/eden/specs/eva-trem-*-release-*.json`                                   |
| Operação               | `docs/operations`                                                             |
| Histórico/conhecimento | `docs/eden` (não é instrução obrigatória)                                     |

`products/super-gestor` (GestorFlow) está marcado como congelado no `AGENTS.md`; confira o estado antes de mexer.

## Rodar checagens

Instale uma vez com `bun install --frozen-lockfile`. Rode só as checagens da área que você mudou:

```bash
bun run typecheck
bun run padrao
bun run format:check
bunx vitest run caminho/do/teste
```

- `bun run padrao` aplica o padrão da Eva; o legado fica numa baseline que só diminui.
- E2E: só com `bun run test:e2e` (isola a rede; precisa de Linux com `unshare` e `iptables`). Não chame `playwright test` direto.
- Não rode a suíte inteira nem `tests/unit/pr156-ephemeral-migration-reconciliation.test.mjs` na sua máquina (passa de 50 minutos); o CI faz isso.
- Resultado local não substitui o CI. PR só de `docs/` não dispara o `ci.yml`.

## Regras que mais pegam

- Nunca faça deploy, aplique migration, altere secret ou ligue provedor externo sem o dono pedir. CI verde não autoriza efeito externo.
- Produção é forward-fix: corrija com novo commit e publique um SHA validado. Sem rollback para SHA antigo.
- Migrations só aditivas ou compensatórias. Não rode `supabase db push` em produção.
- Flags de WhatsApp, e-mail, ERP, cobrança e fila nascem desligadas.
- Credencial vazada: remover e rotacionar; nunca esconder com `.gitleaksignore`.

O texto completo está no `AGENTS.md`; em caso de diferença, vale o `AGENTS.md`.
