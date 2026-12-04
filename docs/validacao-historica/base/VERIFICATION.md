# Verificação da entrega

Execução em 10/11/2026 (UTC), Linux x86_64, Java 21.0.13 e Maven 3.9.11.

## Build e testes

`mvn verify`: **BUILD SUCCESS**. Foram executados **76 testes**, sem falhas ou erros. O teste de capacidade é opt-in e ficou desabilitado nesse comando; foi executado separadamente com sucesso.

| Suíte | Testes aprovados | Evidência |
| --- | ---: | --- |
| Persistência | 24 | PostgreSQL real: transações, concorrência, claims, fencing, retry, expiração, recuperação e webhooks |
| Fila local | 8 | Visibilidade, reentrega, recibos e concorrência |
| Adaptador SQS | 5 | Pedidos e respostas do SDK com cliente falso, sem AWS real |
| Adaptador Meta | 23 | Payload, classificações de erro, timeout e redirecionamento, com servidor HTTP local |
| Webhooks | 7 | Parsing e autenticação HMAC |
| Autenticação HTTP | 4 | Chave, limite do corpo e preservação dos bytes |
| Publicação concorrente | 1 | PostgreSQL real e transporte bloqueado por barreira; publicação sobreposta e commit posterior |
| Aplicação HTTP | 4 | Spring Boot e PostgreSQL reais; criação até entrega simulada, autenticação e validação |

O JAR executável foi empacotado pelo Spring Boot Maven Plugin. Docker Compose e CloudFormation foram fornecidos, mas não executados ou implantados neste ambiente. O PostgreSQL embarcado usado nos testes é 14.22; o Compose está configurado para PostgreSQL 16 e precisa ser validado no ambiente de destino.

O runtime desta execução contém o compilador Java 21, mas não o arquivo `ct.sym` de um JDK completo. A compilação usou `maven.compiler.source=21` e `maven.compiler.target=21`, com `maven.compiler.release` vazio. O projeto mantém a configuração convencional `java.version=21` para JDK 21 completo. PostgreSQL de teste usa TCP local, e o Mockito dos testes usa o mock-maker subclass, sem autoattach de agente.

## Ensaio de capacidade executado

Comando equivalente:

```bash
mvn -Dtest=PipelineCapacityTest -Dcapacity=true \
    -Dcapacity.messages=5000 -Dcapacity.rate=50 test
```

| Medição | Resultado |
| --- | ---: |
| Mensagens inseridas | 5.000 |
| Tempo de inserção | 0,734 s |
| Tempo de processamento | 100,091 s |
| Vazão observada | 49,955 mensagens/s |
| Taxa configurada | 50 mensagens/s |
| Workers no ensaio | 16 |
| Entregas simuladas persistidas | 5.000 |
| Erros de processamento | 0 |
| Mensagens com mais de uma tentativa | 0 |
| Mensagens sem tentativa | 0 |
| Entradas de outbox sem publicação | 0 |

O relatório bruto está em `capacity-local.json`. O ensaio percorreu PostgreSQL, outbox, fila local, consumidores, limitação global, gateway mock e confirmação simulada. A chamada externa mock não introduz latência de rede; os 16 workers do ensaio diferem dos 8 configurados por padrão na aplicação.

**Não foram enviados WhatsApps reais nem processado um milhão de mensagens neste ensaio.** A projeção de aproximadamente 4,32 milhões por 24 horas é somente aritmética sobre uma amostra de 100 segundos. Não é medição de 24 horas nem garantia de entrega.

## Homologação restante

1. Validar uma conta real, o template e os webhooks usando poucos destinatários autorizados.
2. Repetir o teste com SQS, banco e latência equivalentes à produção; dimensionar workers, conexões, retenção e alarmes.
3. Medir uma janela contínua de 24 horas e fazer testes de interrupção de instâncias, atraso de webhooks e indisponibilidade do provedor.
4. Acompanhar entrega confirmada separadamente de aceite, incluindo falhas definitivas, expirações e resultados `UNKNOWN`.

A entrega é uma base executável e testada localmente. A capacidade externa, as quotas e a taxa de entrega aos destinatários precisam ser comprovadas na homologação.
