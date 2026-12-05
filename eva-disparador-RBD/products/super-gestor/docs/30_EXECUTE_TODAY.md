# Executar hoje — roteiro único

## Objetivo

Subir um piloto local completo dos dois produtos sem efeitos financeiros reais.

## Pré-requisitos

- Node.js 22;
- Corepack;
- internet para instalar dependências;
- Docker iniciado;
- clone da EVA acessível;
- portas locais do Supabase livres.

## Comando

```bash
EVA_REPO_PATH=../eva-disparador pnpm today:launch
```

## O que o comando executa

1. instala dependências e gera `pnpm-lock.yaml`;
2. sincroniza componentes e estilos exatos da EVA;
3. executa verificação estrutural;
4. executa format, lint, typecheck, testes e build;
5. inicia o Supabase local;
6. aplica todas as migrations e seeds;
7. gera tipos TypeScript do banco;
8. executa pgTAP e RLS;
9. provisiona Luto Cruzeiro;
10. provisiona Celomar;
11. executa o fluxo demo e Playwright;
12. gera `FULL_VALIDATION_REPORT.json`;
13. executa readiness de piloto;
14. deixa Celomar selecionado para demonstração.

## URLs

- aplicação: `http://localhost:5173`
- segunda via: `http://localhost:5173/segunda-via`
- Supabase Studio: `http://localhost:54323`
- caixa de e-mail local: `http://localhost:54324`

## Demonstração Celomar

```bash
pnpm demo:celomar:data
pnpm client:celomar:validate
pnpm dev
```

A segunda via em modo mock aceita o OTP `123456`. Isso existe somente no modo
demonstrativo. Produção utiliza OTP enviado pelo adapter de notificações.

## Troca de produto

```bash
pnpm client:luto:validate
pnpm client:celomar:validate
```

## Saída esperada

- `pnpm-lock.yaml`;
- tipos do Supabase gerados;
- dois tenants ativos no banco local;
- testes e build verdes;
- `FULL_VALIDATION_REPORT.json`;
- `RELEASE_READINESS_LUTO_PILOT.json`;
- `RELEASE_READINESS_CELOMAR_PILOT.json`.
