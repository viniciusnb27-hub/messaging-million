# AGENTS.md — Yatta Super Gestor

> **CONGELADO (29/10/2026, decisão do dono).** Não escreva código novo, migration nova nem
> function nova aqui, e não faça deploy. Não apague nada (tabelas `gestor.*` e functions
> `gestor-*` publicadas continuam). Trabalho novo de gateway/Paglog/cobrança vai para a EVA
> (`supabase/functions/_shared/payments/`, `src/pages/v11`). Celomar e Cruzeiro são empresas da EVA.

## Missão

Finalizar um SaaS multiempresa e multivertical da Yatta sobre um único núcleo, sem forks por cliente.

## Autoridades

- EVA: aquisição, campanhas, WhatsApp, vendedores e origem comercial;
- Super Gestor: Customer 360, contratos, produtos, ativos, recebíveis e operação;
- Paglog: Pix, boleto, split, liquidação e eventos externos;
- MobiMedical: elegibilidade e domínio clínico externo;
- assinatura: documento final e evidências.

## Invariantes

1. Toda linha de tenant possui `organization_id`.
2. Dinheiro usa centavos inteiros.
3. Contratos e regras recebem versão e snapshot.
4. Webhooks e comandos financeiros são idempotentes.
5. Eventos externos entram por inbox e saem por outbox.
6. Split institucional e comissão são distintos.
7. CPF/CNPJ não revela dados sem OTP.
8. Nenhum dado clínico é persistido.
9. Service role nunca chega ao navegador.
10. O core financeiro é `billing_agreements → receivable_obligations`.
11. Novas verticais usam campos, formulários e workflows configuráveis.
12. Produção exige design EVA exato, build verde, backup restaurado e providers homologados.

## Agentes

- **Terra**: banco, RLS, billing, workers, integrações, observabilidade;
- **Luna**: design EVA, jornadas, formulários, documentos, portal e E2E;
- **QA**: isolamento, segurança, golden tests, reconciliação, backup e release.

## Definition of Done

- `pnpm verify` e E2E verdes;
- migrations aplicadas do zero;
- pgTAP/RLS aprovados;
- dois tenants isolados;
- golden tests aprovados;
- diagnóstico e rollback documentados;
- nenhuma alegação de provider real sem sandbox.
