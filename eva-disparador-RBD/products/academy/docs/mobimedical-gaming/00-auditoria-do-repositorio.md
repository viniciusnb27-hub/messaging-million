# Auditoria do Repositorio

## Evidencias encontradas

- Framework: Next.js 16.2.10 com App Router e React 19.2.4.
- Linguagem: TypeScript strict, alias `@/`, ESLint e Vitest; Playwright cobre desktop e mobile.
- Estilos: Tailwind CSS 4 e componentes shadcn/ui em `src/components/ui`.
- Shell autenticado: `src/app/app/layout.tsx` resolve sessao central e renderiza `AppShell`.
- Autenticacao: GestorUsuarios, cookie HttpOnly e helpers em `src/lib/auth/central-auth.ts`.
- Autorizacao: grants do produto `yatta_academy`; os papeis Academy sao seller, manager, admin e root_admin.
- Multiempresa: `academyCompanyCookie` e catalogo em `src/lib/academy/companies.ts`; MobiMedical e a unica companhia liberada.
- Banco: Postgres proprio, client `pg` em `src/lib/db/client.ts`, migrations SQL idempotentes e repositorios server-only.
- Progresso educacional: `seller_module_progress`, `quiz_attempts`, `simulation_sessions`, `simulation_evaluations` e `seller_score_events`.
- Area MobiMedical: todo `/app/*` com companhia MobiMedical selecionada; `AppShell` aplica a identidade visual e navega para dashboard, aprendizado, simulacoes, leads e perfil.
- Deploy: Docker Compose com migrations pelo script `scripts/migrate-academy.mjs` e releases versionadas na VPS.

## Ponto de integracao

O modulo fica em `/app/gaming` e herda sessao, companhia e `AppShell`. A entrada aparece no menu contextual MobiMedical e no dashboard somente quando a flag server-side autoriza o usuario.

## Decisoes de compatibilidade

O projeto nao possui sistema de feature flags. Foi adotado um guard server-side tipado, sem SDK externo. O PlayCanvas e importado dinamicamente em componente client-only para nao tocar SSR nem o bundle inicial da Academy.

## Riscos e rollback

- WebGL pode estar indisponivel: o Modo Essencial no DOM mantem a missao jogavel.
- Conteudo 3D final ainda nao foi entregue: a cena usa greybox procedural, isolado para troca posterior por GLB.
- O score comercial e a liberacao de leads nao recebem pontos do jogo nesta primeira versao; a missao grava XP e competencias proprias para evitar uma nova superficie de manipulacao de score.
- Rollback: desabilitar `MOBIMEDICAL_GAMING_ENABLED` oculta a feature; migrations sao aditivas e a release anterior pode ser restaurada pelo symlink.
