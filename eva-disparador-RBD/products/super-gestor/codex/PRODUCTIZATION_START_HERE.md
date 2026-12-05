# Productization start

O produto é um SaaS da Yatta. O objetivo é que um novo tenant seja criado por
arquivo de configuração e um comando.

## Primeiro cliente

`tenants/luto-cruzeiro.json`

## Fluxo de execução

```text
tenant config
→ validação
→ plano determinístico
→ migrations
→ organização/unidades
→ branding/domínios
→ módulos/feature flags
→ catálogo vertical
→ integrações fake/sandbox
→ admin invite
→ smoke test
```

## Critérios

- nenhum código específico do cliente dentro do core;
- vertical funerária como template;
- branding por tenant;
- permissões e dados isolados;
- release channel e upgrade por tenant;
- gate de produção.
