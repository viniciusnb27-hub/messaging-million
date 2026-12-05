# Catálogo de eventos

| Evento                                    | Emissor    | Consumidor |
| ----------------------------------------- | ---------- | ---------- |
| `sales.intent.received.v1`                | EVA        | Plataforma |
| `sales.proposal.generated.v1`             | Plataforma | EVA        |
| `contract.signature.requested.v1`         | Plataforma | EVA        |
| `contract.signed.v1`                      | Plataforma | EVA        |
| `billing.charge.created.v1`               | Plataforma | EVA        |
| `billing.payment.confirmed.v1`            | Plataforma | EVA        |
| `billing.payment.refunded.v1`             | Plataforma | EVA        |
| `funeral.subscription.activated.v1`       | Plataforma | EVA        |
| `telemedicine.beneficiary.provisioned.v1` | Plataforma | EVA        |
| `telemedicine.provisioning.failed.v1`     | Plataforma | EVA        |
| `subscription.overdue.v1`                 | Plataforma | EVA        |
| `subscription.suspended.v1`               | Plataforma | EVA        |
| `subscription.cancelled.v1`               | Plataforma | EVA        |
| `commission.eligible.v1`                  | Plataforma | EVA        |

Todo evento possui event ID, aggregate ID, correlation ID, versão, timestamp, source e payload.
