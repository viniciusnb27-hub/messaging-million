# Banco de dados

As migrations estão em `supabase/migrations`.

## Grupos

1. Identidade e RBAC.
2. Pessoas e famílias.
3. Produtos, ofertas e vendas.
4. Contratos e assinaturas.
5. Assinaturas de produto e elegibilidade.
6. Financeiro, split e comissão.
7. Integrações, auditoria e privacidade.
8. Funções e RLS.

## Convenções

- UUID;
- UTC;
- dinheiro em `bigint`;
- JSONB apenas para snapshots e payload externo;
- relações centrais normalizadas;
- identificadores externos únicos por provider;
- tabelas de eventos imutáveis;
- sem CPF em texto aberto;
- sem URLs privadas em texto aberto;
- sem exclusão física para histórico financeiro.

## Geração dos tipos

```bash
pnpm db:start
pnpm db:reset
pnpm db:types
```
