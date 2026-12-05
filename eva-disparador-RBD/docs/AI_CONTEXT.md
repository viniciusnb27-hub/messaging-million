# AI_CONTEXT — EVA em 2 minutos

Leitura curta para uma IA (ou pessoa) entender a plataforma inteira antes de mexer em qualquer coisa.
Regras completas: [AGENTS.md](../AGENTS.md). Documentação de negócio: [docs/empresa](empresa/README.md).
Documentação técnica da MobiMedical para licitação: [docs/licitacao/mobimedical](licitacao/mobimedical/README.md).

## O que é

EVA é o sistema interno do Grupo Yatta (Curitiba/PR): CRM com WhatsApp e agentes de IA, financeiro,
franquias/revendas, Academy (treinamento), Cofre (banco de leads/CNPJ), Éden (base de conhecimento)
e o portal do paciente da MobiMedical. Um único repositório: `github.com/YattaTecnologiaTI/eva-disparador`.

## Produtos

| Produto / módulo              | O que é                                                                              | Estado (out/2026) |
| ----------------------------- | ------------------------------------------------------------------------------------ | ----------------- |
| **MobiMedical**               | Telemedicina por assinatura: portal do paciente, PIX Asaas, ativação de vidas na LSX | Em venda          |
| **MobiPedidos**               | Cardápio digital para restaurantes ("Cardápio Digital" no CRM)                       | Depois; desligado |
| **FreeMobi**                  | Produto da empresa Freemobi                                                          | Depois            |
| **Academy**                   | Treinamento de vendedores (schema `academy` + telas nativas)                         | Em unificação     |
| **CRM / Eva IA**              | Leads, funil, Inbox WhatsApp (UAZAPI), agentes de IA, campanhas, follow-up           | Em uso            |
| **Franquias / revendas**      | Rodízio de leads, comissão, BI por unidade (`/franquia`)                             | Em uso            |
| **Financeiro V11**            | Ofertas, contratos, parcelas, pagamentos, conciliação Asaas, DRE (`eva_finance_*`)   | Em uso            |
| **GestorFlow / Super Gestor** | Gestão de clientes de terceiros (ex.: Cruzeiro Life)                                 | Em homologação    |
| **Éden / Cofre**              | Base de conhecimento; base de ~450 mil CNPJs (nunca apagar)                          | Uso baixo / ativo |

## Stack e topologia

- Front + BFF: React 19 + Vite + TanStack Start (casca, SSR e APIs em `src/routes`), telas por react-router em `src/App.tsx`.
- Banco: Supabase Postgres 17, projeto de produção `cuzhggjtfamlhdvbzafj` (AWS sa-east-1). RLS em 100% de `public`.
  Dados de paciente e segredos ficam no schema `private` (o navegador nunca acessa).
- Edge Functions Deno (~145 pastas no repo, 161 publicadas em prod) em `supabase/functions` (webhooks, workers, integrações). Compartilhado em `supabase/functions/_shared`.
- Hoje: VPS Contabo (UE) com Docker (migração da aplicação para AWS sa-east-1 decidida pelo dono em 23/10/2026): Traefik (Easypanel, borda) → Caddy estável → container `eva-web-<sha>`; `eva-scheduler` (rotinas);
  worker `workers/eva-queue`.
- Integrações: Asaas (PIX/assinatura), LSX (plataforma clínica MobiMedical), UAZAPI (WhatsApp), Salvy (números), Resend (e-mail),
  OpenAI/Gemini/DeepSeek (IA), BrasilAPI.

## Onde fica cada coisa

| Preciso de…                   | Vá em                                                                                              |
| ----------------------------- | -------------------------------------------------------------------------------------------------- |
| Telas atuais                  | `src/pages/v11` (legado em `src/pages`). Se existe v11, altere a v11.                              |
| Menu                          | `src/components/eva/nav.ts`, `src/lib/eva/c-level-spaces.ts`                                       |
| Rotas                         | `src/App.tsx`, `src/lib/eva/v11/planned-routes.tsx`, `src/lib/eva/v11/modules.ts`                  |
| Portal do paciente (UI + BFF) | `src/components/patient`, `src/lib/patient-*` (BFF: `src/lib/patient-auth-server.ts`)              |
| Migrations / testes de banco  | `supabase/migrations`, `supabase/tests` (pgTAP)                                                    |
| Testes de app                 | `tests/` e `*.test.ts` (vitest); E2E só por `bun run test:e2e` (Linux, rede isolada)               |
| Deploy                        | `.github/workflows/deploy-production.yml` + `scripts/deploy-production-vps.sh`                     |
| Escopos de release            | `docs/eden/specs/*.json` (pacote PR156 e trens), `scripts/eden/check-trem-unico-release-scope.mjs` |
| Agendador                     | `scripts/eva-scheduler.mjs` (flags em `scheduler.env` na VPS)                                      |
| Segredos                      | Só nomes: `docs/empresa/tecnologia.md` §4. Valores nunca no repo.                                  |

## Regras de produção (não negociáveis)

1. Nunca faça deploy, aplique migration, altere secret ou ligue provedor externo sem o dono pedir. CI verde não autoriza efeito externo.
2. Produção é só forward-fix: novo commit → SHA imutável validado → conferir `/readyz` (cabeçalho `X-EVA-Release`). Sem rollback.
3. Migrations só aditivas ou compensatórias. Prod e repo divergem: nunca `supabase db push` em prod.
4. Nunca apague edge function remota "inesperada" (muitas são webhooks). Edge nova/alterada só pelo repo + workflow.
5. RPC nova: `SECURITY INVOKER`; se `DEFINER`, justificar, `search_path` fixo, GRANT restrito. Tabela nova: RLS + policy.
6. WhatsApp, e-mail, ERP, Salvy, cobrança e fila nascem desligados por flag.
7. Credencial vazada: remover e rotacionar; nunca `.gitleaksignore`.
8. Uma tarefa = uma branch = um PR pequeno. Revisão humana em login/auth, portal do paciente, financeiro/Asaas, RLS/tenant e deploy.

## Checagens rápidas

```bash
bun run format:check
```

```bash
bun run typecheck
```

```bash
bun run test
```
