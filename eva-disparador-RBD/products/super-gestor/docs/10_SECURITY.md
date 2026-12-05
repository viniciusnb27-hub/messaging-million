# Segurança

## Identidade

- Supabase Auth;
- MFA obrigatório para proprietário, administrador e financeiro;
- perfis bloqueáveis;
- menor privilégio;
- RLS.

## Dados

- CPF por hash + último bloco + conteúdo cifrado;
- documentos em storage privado;
- URLs temporárias;
- logs mascarados;
- sem prontuário;
- retenção configurável.

## Integrações

- segredos em ambiente/cofre;
- HMAC;
- replay protection;
- idempotência;
- rate limit;
- CAPTCHA no onboarding;
- timeout e circuit breaker;
- sandbox separado.

## Financeiro

- centavos inteiros;
- comandos idempotentes;
- ledger append-only;
- reversões;
- reconciliação diária;
- dupla aprovação para pagamento de comissões;
- nenhuma confirmação baseada em redirect.

## Gates

- SAST/dependency review;
- secret scan;
- teste de RLS;
- teste de restauração;
- teste de webhook duplicado;
- teste de timeout incerto.
