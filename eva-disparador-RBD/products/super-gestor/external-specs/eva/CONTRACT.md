# Contrato EVA ↔ Yatta Gestor

A EVA envia intenção comercial; o Yatta Gestor devolve resultados operacionais.

## A EVA pode enviar

- lead ID;
- vendedor;
- campanha;
- contato mínimo;
- oferta desejada;
- consentimento comercial;
- metadados de origem.

## O Yatta Gestor não devolve

- credenciais Paglog;
- contas bancárias;
- documentos completos;
- CPF completo;
- dados clínicos;
- prontuário;
- conteúdo médico.

## Segurança

- HMAC;
- timestamp;
- event ID;
- correlation ID;
- replay window;
- inbox/outbox;
- retries;
- DLQ.
