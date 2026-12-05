# TERRA — BANCO, RLS E REPOSITORIES

## Objetivo

Homologar o Supabase local e criar a camada de persistência.

## Tarefas

1. Aplicar todas as migrations.
2. Corrigir SQL sem apagar migrations aplicadas.
3. Gerar `database.types.ts`.
4. Criar repositories tipados por domínio:
   - people/households;
   - catalog;
   - sales;
   - contracts;
   - billing;
   - commission;
   - telemedicine;
   - integrations.
5. Criar comandos transacionais via RPC para:
   - converter proposta em pedido;
   - gerar contrato;
   - criar invoice;
   - registrar payment;
   - criar split;
   - gerar comissão;
   - transicionar estados.
6. Bloquear escrita financeira direta pelo frontend.
7. Criar testes pgTAP e integração.

## Evidências

- RLS por perfil;
- vendedor A não acessa carteira B;
- financeiro não edita catálogo;
- atendimento não paga comissão;
- webhook duplicado não duplica transação;
- audit log criado.
