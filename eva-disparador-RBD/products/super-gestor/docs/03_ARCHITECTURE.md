# Arquitetura

```text
EVA ──API/eventos──► Plataforma Luto Cruzeiro
                           │
                           ├──► Paglog
                           ├──► Assinatura
                           └──► MobiMedical/LSX
```

## Estilo

Monólito modular com:

- React;
- API/Edge Functions;
- Supabase/Postgres;
- storage privado;
- inbox/outbox;
- jobs de reconciliação.

## Limites

- bancos isolados;
- comunicação externa apenas por contratos;
- service role somente no servidor;
- dados clínicos não atravessam o limite da MobiMedical;
- Paglog não contém regras de contrato;
- EVA não contém o ledger da funerária.

## Modos

- `fake`: desenvolvimento integral sem terceiros;
- `sandbox`: homologação;
- `production`: bloqueado por gates e feature flags.
