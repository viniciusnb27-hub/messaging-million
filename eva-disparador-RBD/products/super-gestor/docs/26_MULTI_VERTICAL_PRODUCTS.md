# Dois produtos comerciais sobre o mesmo núcleo Yatta

A Yatta venderá dois produtos separados, mas não manterá duas bases de código.

## Produto 1 — Yatta Gestor de Planos e Benefícios

Primeiro tenant: Luto Cruzeiro.

Módulos principais:

- clientes e famílias;
- planos mensais;
- titulares e dependentes;
- contratos;
- assinatura;
- cobrança recorrente;
- split;
- comissão;
- funeral;
- telemedicina;
- portal do cliente;
- autocadastro;
- integração comercial com a EVA.

## Produto 2 — Yatta Gestor de Patrimônio e Recebíveis

Primeiro tenant: Celomar.

Módulos principais:

- clientes pessoa física e jurídica;
- veículos e imóveis;
- venda de veículo à vista;
- venda de veículo parcelada;
- locação de imóveis;
- locação de veículos para motoristas de aplicativo;
- despesas dos ativos;
- cronogramas de recebíveis;
- parcelas, atraso e renegociação;
- segunda via por CPF/CNPJ com OTP;
- Pix e boleto Paglog;
- contratos e assinatura;
- dashboards patrimoniais e financeiros.

## Núcleo compartilhado

Ambos reutilizam:

- identidade e RBAC;
- multiempresa;
- design system da EVA/Yatta;
- clientes;
- contratos;
- documentos;
- assinatura;
- faturas;
- cobranças;
- pagamentos;
- Paglog;
- split;
- comissão;
- auditoria;
- inbox/outbox;
- jobs;
- importação;
- relatórios;
- control plane da Yatta;
- provisionamento e releases.

## Regra de arquitetura

Não criar forks por cliente ou vertical. Cada tenant habilita módulos e um template vertical. Regras específicas ficam em configuração versionada, packages de vertical e templates de documentos.
