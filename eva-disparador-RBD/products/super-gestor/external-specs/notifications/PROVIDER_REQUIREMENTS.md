# Requisitos do provider de notificações e OTP

## Canais

- WhatsApp, preferencialmente através da EVA;
- SMS;
- e-mail;
- status de entrega e falha;
- fallback configurável.

## Operações

- enviar template;
- enviar OTP;
- consultar entrega;
- cancelar mensagem agendada;
- receber webhook de entrega;
- controlar opt-out;
- limitar tentativas;
- rastrear request ID e idempotency key.

## Segurança do OTP

- nunca retornar o código em produção;
- expiração configurável;
- hash no banco;
- limite de tentativas;
- rate limit por IP, documento e tenant;
- resposta neutra para documento existente ou inexistente;
- proibição de CPF/CNPJ ou contato completo em logs.

## Homologação

1. entrega WhatsApp;
2. fallback SMS;
3. fallback e-mail;
4. destino inválido;
5. provider indisponível;
6. timeout com resultado incerto;
7. webhook duplicado;
8. opt-out;
9. rate limit;
10. OTP expirado;
11. tentativa excedida;
12. auditoria e reconciliação.
