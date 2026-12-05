# Portal público de segunda via

## Objetivo

Permitir que o cliente obtenha Pix ou boleto atualizado sem login tradicional.

## Fluxo seguro

```text
CPF/CNPJ
→ resposta neutra
→ OTP enviado ao contato cadastrado
→ token temporário
→ lista apenas das próprias parcelas
→ cálculo atualizado
→ seleção Pix ou boleto
→ emissão Paglog
→ auditoria
```

CPF ou CNPJ sozinho nunca revela contrato, bem, saldo ou contato completo.

## Proteções

- CPF/CNPJ normalizado e comparado por hash;
- resposta resistente à enumeração;
- OTP de seis dígitos;
- OTP armazenado somente como hash;
- OTP de notificação cifrado no outbox;
- limite de tentativas;
- limite por IP;
- token de sessão com expiração;
- IP e user-agent armazenados por hash;
- nenhum acesso anônimo direto às tabelas;
- consulta sempre limitada ao tenant e à contraparte verificada;
- emissão idempotente;
- logs de acesso;
- kill switch em produção;
- provider real bloqueado até homologação Paglog.

## Valor atualizado

O cálculo considera, conforme a regra versionada do contrato:

```text
saldo principal
+ multa
+ juros diários
+ correção
- desconto antecipado
= total atualizado
```

A tela e o documento de segunda via mostram a composição. A emissão guarda o snapshot para auditoria.
