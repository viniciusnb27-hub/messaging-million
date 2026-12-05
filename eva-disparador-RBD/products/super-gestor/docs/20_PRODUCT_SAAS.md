# Yatta Gestor de Negócios como produto

## Princípio

Um único código atende todos os clientes. Não existem forks por cliente.

A variação ocorre por:

- tenant;
- marca;
- plano;
- módulos;
- template vertical;
- feature flags;
- configurações versionadas;
- integrações;
- domínios.

## Camadas

### Control plane Yatta

Administra clientes, licenças, templates, releases, provisionamento, suporte e upgrades.

### Data plane do tenant

Administra a operação do cliente, sempre isolada por `organization_id`.

### Template vertical

Acrescenta módulos e regras específicas sem quebrar o núcleo.

## Primeiro vertical

Planos funerários + telemedicina.

## Próximos verticais possíveis

- comércio e distribuição;
- clínicas e benefícios;
- serviços recorrentes;
- assinaturas e associações;
- equipes externas;
- franquias.
