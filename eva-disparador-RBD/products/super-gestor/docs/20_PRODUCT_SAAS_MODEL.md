# Produto SaaS da Yatta

O Yatta Gestor de Negócios é um único produto multiempresa. Cada cliente é um
tenant com branding, módulos, integrações, regras e dados isolados.

## Não usar forks

Um novo cliente deve ser criado com:

- `tenants/<slug>.json`;
- template vertical;
- plano;
- feature flags;
- configuração comercial;
- provisionamento idempotente.

Correções do core são distribuídas por release channel e assignment por tenant.
