# Executar em minutos

## Primeiro cliente

```bash
unzip yatta-gestor-negocios-ready.zip
cd yatta-gestor-negocios-ready
./scripts/client-luto-bootstrap.sh
pnpm dev
```

## Novo cliente

```bash
pnpm tenant:new -- novo-cliente "Novo Cliente" admin@cliente.com.br
# edite preços, módulos, branding e integrações
pnpm tenant:provision -- --config tenants/novo-cliente.json
```

## Produção

```bash
RELEASE_TARGET=production pnpm release:check
```

O comando deve falhar enquanto contrato, preço, split, comissão, migração,
providers e design EVA não estiverem homologados.
