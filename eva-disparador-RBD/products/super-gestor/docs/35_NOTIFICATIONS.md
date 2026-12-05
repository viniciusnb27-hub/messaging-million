# Central de notificações

Canais: WhatsApp, e-mail, SMS e in-app. A EVA pode ser provider do WhatsApp, mas o core usa uma interface independente.

## Fluxo

```text
evento
→ template versionado
→ preferência/consentimento
→ mensagem cifrada
→ worker
→ provider
→ tentativa/status
```

OTP e notificações transacionais têm idempotência, limite de tentativas e logs mascarados. O worker está em `supabase/functions/notification-worker`.
