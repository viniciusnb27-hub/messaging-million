# Codex — começar aqui

Você recebeu o **Yatta Super Gestor 3.0**. O produto já contém Customer 360, motor universal de recebíveis, workflows, formulários, notificações, documentos, importação, suporte e operação SaaS.

## Não recomece

- não troque a stack;
- não crie forks por cliente;
- não crie outro motor financeiro;
- não remova RLS, OTP ou idempotência;
- não invente endpoints externos.

## Um comando

```bash
EVA_REPO_PATH=../.. bash scripts/codex-go.sh
```

Caso o clone privado precise ser obtido no ambiente:

```bash
EVA_GITHUB_REPOSITORY=YattaTecnologiaTI/eva-disparador \
GH_TOKEN="$GH_TOKEN" \
bash scripts/codex-go.sh
```

## Ordem de correção

1. instalação e `pnpm-lock.yaml`;
2. `pnpm product:validate` e `pnpm golden:test`;
3. design EVA exato e limpo;
4. `pnpm verify`;
5. migrations, tipos e pgTAP;
6. provisionamento dos dois tenants;
7. E2E e isolamento;
8. relatório.

## Providers

Mantenha `FAKE` até haver documentação e sandbox. Produção depende de Paglog, assinatura, MobiMedical, notificações/WhatsApp e aprovação jurídica/comercial.

## Resultado esperado

- `pnpm-lock.yaml`;
- design manifest com commit;
- banco resetável do zero;
- tipos reais do Supabase;
- testes verdes;
- Luto e Celomar provisionados;
- segunda via universal funcional;
- diagnósticos em `validation/`;
- produção corretamente bloqueada enquanto houver pendências externas.
