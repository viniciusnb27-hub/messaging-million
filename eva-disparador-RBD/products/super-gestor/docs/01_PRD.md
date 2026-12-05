# PRD — Plataforma Luto Cruzeiro

## Usuários

- proprietário;
- administrador;
- gerente;
- financeiro;
- supervisor;
- vendedor;
- atendimento;
- operador funerário;
- operador de telemedicina;
- auditor;
- cliente.

## Jornadas principais

### Venda originada na EVA

1. EVA qualifica o lead.
2. EVA envia `sales.intent.received.v1`.
3. Plataforma cria onboarding.
4. Cliente cadastra família.
5. Plataforma calcula a oferta.
6. Documentos são gerados e assinados.
7. Paglog cria Pix ou boleto.
8. Webhook confirma o pagamento.
9. Funeral inicia vigência/carência.
10. Telemedicina é provisionada.
11. Comissão é criada.
12. Plataforma devolve eventos à EVA.

### Cliente legado

1. Importar cadastro e dependentes.
2. Anexar contrato físico.
3. Registrar condições financeiras.
4. Marcar contrato como legado.
5. Criar cobrança futura.
6. Ofertar telemedicina por aditivo independente.

## Escopo

- organização e acessos;
- pessoas e famílias;
- vendedores;
- catálogo versionado;
- ofertas;
- motor de preços;
- propostas e pedidos;
- contratos;
- assinatura eletrônica;
- faturamento;
- Paglog;
- split;
- comissão;
- telemedicina;
- assistência funerária mínima;
- portal;
- relatórios;
- auditoria;
- importação.

## Fora da primeira fase

- prontuário;
- operação clínica;
- estoque de urnas;
- frota;
- preparação;
- cerimonial;
- gestão completa de cemitério;
- folha de pagamento;
- contabilidade oficial.
