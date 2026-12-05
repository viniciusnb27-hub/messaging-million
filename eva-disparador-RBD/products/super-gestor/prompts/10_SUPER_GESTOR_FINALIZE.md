# PROMPT FINAL DO CODEX — YATTA SUPER GESTOR 3.0

Você recebeu um produto já arquitetado e implementado. **Não recomece, não troque a stack e não crie forks por cliente.**

## Missão

Certificar o pacote, aplicar o design exato da EVA, executar o banco local, corrigir falhas residuais e deixar os dois pilotos navegáveis:

1. Yatta Gestor de Planos e Benefícios — Luto Cruzeiro;
2. Yatta Gestor de Patrimônio e Recebíveis — Celomar.

## Fonte da verdade

Leia nesta ordem:

1. `AGENTS.md`;
2. `CODEX_START_HERE.md`;
3. `codex/DECISIONS_LOCKED.md`;
4. `codex/taskboard.yaml`;
5. `docs/31_SUPER_GESTOR_CORE.md`;
6. `docs/33_UNIVERSAL_BILLING.md`;
7. `docs/34_PRODUCT_FACTORY.md`;
8. `docs/37_CODEX_ONE_COMMAND.md`;
9. `RUNTIME_VALIDATION_REQUIRED.md`.

## Um comando

Com Docker iniciado, internet e acesso ao repositório privado da EVA:

```bash
EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh
```

Caso a EVA ainda não esteja clonada:

```bash
EVA_GITHUB_REPOSITORY=yattatecnologia-stack/eva-disparador \
GH_TOKEN="$GH_TOKEN" \
bash scripts/codex-go.sh
```

## O comando deve concluir

- `pnpm-lock.yaml` criado e usado;
- design EVA sincronizado de commit limpo;
- `product:validate` verde;
- testes dourados verdes;
- lint, typecheck, Vitest e build verdes;
- Supabase iniciado;
- 52 migrations aplicadas do zero;
- tipos Supabase reais gerados;
- pgTAP e RLS verdes;
- Luto Cruzeiro provisionada;
- Celomar provisionado;
- E2E dos dois produtos verde;
- segunda via universal por CPF/CNPJ + OTP verde;
- isolamento entre tenants comprovado;
- diagnósticos, SBOM e readiness gerados.

## Divisão de agentes

### Terra

- migrations e RLS;
- Universal Billing;
- Paglog fake/sandbox;
- inbox/outbox/workers;
- Customer 360 repositories;
- jobs, observabilidade e backup;
- integração EVA/MobiMedical/assinatura somente com documentação oficial.

### Luna

- interface usando exclusivamente `@yatta/ui`;
- formulários configuráveis;
- workflows;
- documentos;
- importador;
- Customer 360;
- portal do cliente e segunda via;
- acessibilidade e Playwright.

### Guardião QA

- build e testes;
- RLS entre tenants;
- duplicidade e idempotência;
- timeout externo incerto;
- split, pagamento, estorno e comissão;
- OTP, enumeração, sessão e replay;
- backup/restore;
- readiness GO/NO-GO.

## Regras inegociáveis

1. Um único motor financeiro: `billing_agreements`, `billing_schedules`, `receivable_obligations`, `charges`, `payment_transactions` e `payment_allocations`.
2. Não criar motores separados para funeral, veículos ou imóveis.
3. Não criar forks da aplicação por tenant.
4. Dinheiro em centavos inteiros.
5. Pagamento confirmado somente por evento validado do provider.
6. Webhooks com event ID único, inbox e processamento assíncrono.
7. Contratos e regras versionados; nada retroativo.
8. Dados clínicos permanecem na MobiMedical/LSX.
9. CPF/CNPJ isolado nunca revela recebíveis; OTP obrigatório.
10. Service role somente no servidor.
11. Não inventar endpoints Paglog, MobiMedical ou assinatura.
12. Produção deve permanecer bloqueada enquanto houver preços, contratos, APIs ou dados não aprovados.

## Correções permitidas

- erros reais apontados por lint/typecheck/test/build/Postgres;
- tipos gerados;
- ajustes pequenos de migrations ainda não aplicadas;
- repositories e bindings UI;
- fixtures e testes;
- documentação de evidência.

## Correções proibidas

- trocar React/Supabase;
- remover RLS;
- simplificar OTP para consulta só por CPF/CNPJ;
- gravar dados clínicos;
- confirmar pagamento por redirect;
- criar endpoints externos por suposição;
- marcar integração como pronta sem sandbox.

## Evidência final

Gerar em `validation/`:

- `codex-preflight.json`;
- `product-factory.json`;
- `golden-tests.json`;
- `design-check.json`;
- relatórios pgTAP/RLS;
- relatório Playwright;
- diagnóstico de ambos os tenants;
- `backup-restore-drill.json` com `restoreStatus=PASSED` após restauração temporária;
- `FULL_VALIDATION_REPORT.json`;
- readiness de piloto para ambos.

Ao concluir, responda apenas com:

1. status do piloto;
2. comandos executados;
3. testes aprovados;
4. correções realizadas;
5. bloqueadores externos de produção;
6. links ou caminhos das evidências.
