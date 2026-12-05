# Solicitação técnica — MobiMedical/LSX

Precisamos de sandbox e API para:

- criar beneficiário;
- detectar beneficiário existente;
- alterar dados cadastrais;
- consultar status;
- suspender;
- reativar;
- cancelar;
- reenviar primeiro acesso;
- receber webhooks;
- conciliar ativos.

## Campos

Informar quais são obrigatórios:

- nome;
- CPF;
- nascimento;
- e-mail;
- WhatsApp;
- código do plano;
- identificador da funerária;
- identificador da família;
- identificador interno da pessoa.

## Limite de dados

A integração não deve transferir prontuário, diagnóstico, receita, atestado,
gravação ou histórico clínico para o Gestor ou para a EVA.
