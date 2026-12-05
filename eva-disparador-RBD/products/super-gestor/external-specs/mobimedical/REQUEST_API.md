# Solicitação técnica — MobiMedical/LSX

## Operações necessárias

- criar beneficiário;
- consultar por identificador;
- consultar por CPF;
- atualizar cadastro;
- suspender;
- reativar;
- cancelar;
- reenviar primeiro acesso;
- listar divergências;
- webhooks.

## Campos

Informar obrigatoriedade, formato e limites para:

- nome;
- CPF;
- nascimento;
- e-mail;
- WhatsApp;
- código do produto;
- organização/parceiro;
- contrato;
- família;
- identificador idempotente.

## Regras

- beneficiário já existente;
- CPF duplicado;
- e-mail compartilhado;
- dependente menor;
- alteração de titular;
- exclusão;
- suspensão por inadimplência;
- reativação;
- cancelamento parcial;
- prazo de ativação.

## Dados proibidos no Yatta Gestor

A integração não deverá trazer prontuário, diagnóstico, receita, atestado, gravação ou histórico clínico.
