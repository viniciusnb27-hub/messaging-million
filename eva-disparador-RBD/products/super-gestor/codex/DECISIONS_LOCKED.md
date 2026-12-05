# Decisões bloqueadas — Yatta Super Gestor 3.0

1. Existe um único repositório, um único núcleo e nenhum fork por cliente.
2. Cada tenant possui isolamento por `organization_id`, RLS e storage privado.
3. Existem dois produtos comerciais iniciais:
   - Yatta Gestor de Planos e Benefícios;
   - Yatta Gestor de Patrimônio e Recebíveis.
4. Luto Cruzeiro e Celomar são tenants, não versões separadas do código.
5. EVA é front-office comercial da vertical de planos; não é o ledger financeiro.
6. Super Gestor é autoridade de Customer 360, contratos, ativos, produtos, acordos e recebíveis.
7. O gateway de pagamento escolhido por empresa (Asaas ou Paglog) é só o processador
   financeiro; regras contratuais e ledger permanecem no Super Gestor.
   - Texto anterior (até 17/10/2026): "Paglog é o processador financeiro; regras contratuais e
     ledger permanecem no Super Gestor."
8. Gateway da Luto Cruzeiro do Sul (decisão do dono, 17/10/2026): **Asaas, com conta própria
   no CNPJ da Luto**. A Paglog só entra se o cliente exigir e, mesmo assim, só com documentação
   oficial e sandbox. Nunca usar a conta Asaas de produção da MobiMedical em banco de testes.
   Cada empresa escolhe o gateway na configuração dela (`organization_payment_settings`, da
   migration `202610170001_payment_gateway_settings.sql`); esta decisão não muda o Celomar.
   - Texto anterior (até 17/10/2026): "Paglog substitui Asaas neste produto e só entra com
     documentação oficial e sandbox."
   - Pendente: a cobrança do plano funerário ainda grava `PAGLOG` fixo e não passa pelo motor
     universal (ver `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`).
9. MobiMedical/LSX preserva o domínio clínico; nenhum prontuário é copiado.
10. Um único motor financeiro atende todas as verticais:
    - `billing_agreements`;
    - `billing_components`;
    - `billing_agreement_schedules` (até 17/10/2026 esta lista dizia `billing_schedules`; a
      migration 025 corrigida usa `billing_agreement_schedules`, e `billing_schedules` é a
      tabela da mensalidade funerária, que não deve ser renomeada);
    - `receivable_obligations`;
    - `charges`;
    - `payment_transactions`;
    - `payment_allocations`.
11. Tipos de acordo suportados: único, parcelas fixas, recorrente, híbrido e por uso.
12. A segunda via é universal e exige OTP; CPF/CNPJ isolado não revela dados.
13. Campos, formulários, documentos e workflows devem ser configuráveis.
14. Contratos, preços, splits, comissões e regras recebem versão e snapshot.
15. Split institucional e comissão de vendedor são domínios diferentes.
16. Dinheiro sempre usa centavos inteiros.
17. Webhooks usam HMAC/assinatura, event ID, inbox, retry e DLQ.
18. Comandos financeiros usam idempotency key e reconciliação de resultado incerto.
19. Comunicação com EVA, Paglog, MobiMedical e assinatura ocorre por API/eventos, nunca por banco compartilhado.
20. A stack permanece React, TypeScript, Supabase/Postgres, Vite, Vitest e Playwright.
21. O design oficial vem da EVA através de `@yatta/ui`; produção exige snapshot exato de commit limpo.
22. Providers fake permanecem até documentação, sandbox e testes contratuais.
23. Produção permanece bloqueada sem regras comerciais, jurídico, migração, backup restaurado e canário.
24. O Codex deve corrigir apenas falhas concretas de runtime, sem redesenhar o produto.
