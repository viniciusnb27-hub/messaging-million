# ADR-002 — Banco separado da EVA

## Decisão

Novo repositório e novo Supabase.

## Motivo

- isolamento de clientes;
- LGPD;
- risco financeiro;
- autonomia de produto;
- menor impacto sobre produção;
- migração independente.

## Integração

API e eventos assinados. Nenhuma escrita cruzada em tabelas.
