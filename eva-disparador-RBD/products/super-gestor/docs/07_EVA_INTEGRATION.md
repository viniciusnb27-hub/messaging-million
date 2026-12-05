# Integração EVA

## Entrada

A EVA envia:

- event ID;
- lead ID;
- vendedor;
- campanha;
- contato mínimo;
- produtos de interesse;
- metadados comerciais.

A plataforma devolve um onboarding seguro.

## Saída

Eventos principais:

- `sales.proposal.generated.v1`;
- `contract.signed.v1`;
- `billing.charge.created.v1`;
- `billing.payment.confirmed.v1`;
- `funeral.subscription.activated.v1`;
- `telemedicine.beneficiary.provisioned.v1`;
- `subscription.overdue.v1`;
- `subscription.cancelled.v1`;
- `commission.eligible.v1`.

## Segurança

- HMAC;
- event ID;
- timestamp;
- proteção contra replay;
- inbox/outbox;
- retentativas;
- DLQ;
- payload mínimo;
- nenhum acesso direto ao banco.
