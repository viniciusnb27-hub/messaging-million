# Validação local — incremento de piloto Meta

Data: 11/11/2026. Resultado: **BUILD SUCCESS**.

## Verificado por execução

- Build e suíte Maven: **148 casos, 147 aprovados, zero falhas/erros e um teste de capacidade opt-in ignorado**.
- Java 21.0.13, Maven 3.9.11 e PostgreSQL embarcado 14.22 nos testes. Os Compose de homologação apontam para PostgreSQL 16, ainda não executado neste incremento.
- Migrações V1 + V2 em banco vazio; inicialização da aplicação e modo mock/local com a proteção do piloto inativa.
- Rejeição de lote misto antes da persistência; campanha, destinatário e template conferidos novamente pelo gateway.
- Contador de chamadas compartilhado em PostgreSQL, incluindo disputa concorrente, reconstrução dos componentes e rollback de uma transação externa. Reservas confirmadas não são devolvidas após resultado incerto.
- Recusa quando o teto configurado diverge do persistido; payload recebido pelo gateway precisa corresponder à mensagem armazenada.
- Testes existentes de webhook, adaptador HTTP, idempotência, concorrência, outbox e transporte preservados. Os testes usam servidores/dublês locais; não invocam a Meta nem a AWS reais.

A primeira execução identificou uma expectativa de exceção incompatível no teste de configuração inválida. O parsing foi ajustado para falhar com mensagem sanitizada, e a suíte completa passou na nova execução. Nenhum erro pendente foi ocultado.

## Conferido por inspeção

- Arquivos Compose: sintaxe YAML, nomes de projeto, volumes separados, publicação das APIs somente em loopback e ausência de publicação da porta PostgreSQL.
- Meta: piloto fixo habilitado, um worker, taxa de uma chamada/s e uma tentativa; modo real exige habilitação explícita.
- Instalador: hashes, preservação de alterações locais desconhecidas, backup e restauração em falha de cópia. O pacote não altera o Compose original nem reinicia containers.
- Scripts PowerShell escritos para Windows PowerShell 5.1, com revisão estática. **Não executados em Windows/PowerShell neste ambiente.**
- Integridade do ZIP e hashes dos arquivos incluídos.

## Ainda não validado

- Docker Desktop/PowerShell no computador do usuário; AWS SQS/DLQ e IAM reais.
- Entrega WhatsApp, token, template, autorização dos destinatários e assinatura do webhook pela infraestrutura pública real.
- Funcionamento por 24 horas, credenciais renováveis, comportamento sob falhas reais e autorização de um milhão de destinatários/dia pelo provedor.

O teto persistido limita chamadas por campanha. A lista de destinatários e o template são configuração da instância: este roteiro usa uma única instância e exige mantê-los estáveis durante o piloto. Não representa um limite histórico de destinatários únicos nem a quota da Meta.

O teste de um milhão anterior permanece evidência do caminho mock/local. Ele não foi repetido neste incremento. Resumos por classe estão em `test-summaries.txt`.
