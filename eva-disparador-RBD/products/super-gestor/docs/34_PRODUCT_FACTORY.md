# Fábrica de produtos e tenants

## Configurável sem código

- módulos;
- campos;
- formulários;
- workflows;
- documentos;
- notificações;
- regras financeiras;
- identidade visual;
- integrações;
- readiness.

## Fontes de verdade

- `config/product-factory/catalog.json`;
- `config/forms/catalog.json`;
- `config/workflows/catalog.json`;
- `config/tenants/<slug>/business-rules.json`;
- `tenants/<slug>.json`.

Validação:

```bash
pnpm product:validate
pnpm golden:test
```

## Criar um tenant em segundos

### Produto de planos e benefícios

```bash
pnpm tenant:new -- nova-operacao "Nome da Operação" admin@empresa.com \
  --product=plans \
  --admin-name="Administrador" \
  --domain=app.empresa.com
```

### Produto patrimonial e recebíveis

```bash
pnpm tenant:new -- nova-patrimonial "Nome da Empresa" admin@empresa.com \
  --product=assets \
  --admin-name="Administrador" \
  --domain=app.empresa.com
```

O comando cria:

- `tenants/<slug>.json`;
- `config/tenants/<slug>/business-rules.json`;
- módulos da vertical;
- integrações em modo `FAKE`;
- bloqueios de produção;
- administrador inicial;
- próximos comandos de validação e planejamento.
