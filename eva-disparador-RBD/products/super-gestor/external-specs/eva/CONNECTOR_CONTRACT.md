# Contrato EVA ↔ Yatta Gestor de Negócios

## EVA envia

- event ID;
- lead ID;
- vendedor;
- campanha;
- contato mínimo;
- produtos de interesse;
- metadados comerciais.

## Gestor devolve

- proposta criada;
- assinatura pendente;
- contrato assinado;
- cobrança criada;
- pagamento confirmado;
- produto ativo;
- produto suspenso;
- produto cancelado;
- provisioning falho;
- comissão elegível.

## Segurança

- HMAC;
- timestamp;
- event ID;
- proteção contra replay;
- inbox/outbox;
- retentativas;
- DLQ;
- payload mínimo;
- nenhum acesso direto aos bancos;
- nenhum dado clínico.
