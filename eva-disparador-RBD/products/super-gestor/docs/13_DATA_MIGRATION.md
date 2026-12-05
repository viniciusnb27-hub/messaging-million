# Migração de contratos físicos

## Etapas

1. Inventário.
2. Digitalização.
3. Planilha padronizada.
4. Validação de CPF e contato.
5. Deduplicação.
6. Dry run.
7. Relatório de erros.
8. Importação de pessoas.
9. Importação de família.
10. Contrato `LEGACY`.
11. Anexo do documento.
12. Saldo e próxima cobrança.
13. Conferência amostral.
14. Reconciliação total.

## Regras

- contrato antigo não vira venda nova;
- não alterar condição histórica;
- dados ausentes ficam marcados;
- anexos preservam hash;
- toda correção fica auditada;
- telemedicina posterior gera contrato/aditivo independente.
