# ADR-001 — Monólito modular

## Decisão

Usar uma aplicação web, um banco e funções de integração organizados por domínio.

## Motivo

Uma unidade, aproximadamente 30 funcionários e 15 vendedores não justificam microserviços. O monólito modular reduz implantação, custo, observabilidade e risco transacional.

## Consequência

Interfaces de providers preservam possibilidade de extração futura.
