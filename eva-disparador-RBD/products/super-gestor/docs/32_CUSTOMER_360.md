# Customer 360 universal

A conta do cliente representa pessoa, empresa ou família e reúne relações, contratos, produtos, ativos, recebíveis, pagamentos, documentos, notas, tarefas e linha do tempo.

## Regras

- uma conta por contraparte/família dentro do tenant;
- CPF/CNPJ em hash e conteúdo cifrado;
- merge auditado, sem exclusão silenciosa;
- busca por nome, documento mascarado, contrato, ativo e contato;
- timeline gerada por eventos dos módulos;
- acesso sempre limitado por `organization_id` e permissões.

A implementação está em `202609200026_customer_360.sql` e nas views da migration 36.
