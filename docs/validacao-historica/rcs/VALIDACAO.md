# Validação do incremento RCS Twilio

Este relatório descreve o alcance da validação local. Consulte [test-summaries.txt](test-summaries.txt) para os totais e os resultados finais gerados a partir da execução Maven. Os totais não são reproduzidos aqui para evitar divergência com esse registro.

## Ambiente e método

- Ambiente de desenvolvimento Linux com Java 21.
- Testes de persistência com PostgreSQL embedded 14.22.
- Testes do adaptador HTTP e dos callbacks com servidores, respostas e assinaturas de teste locais.
- Verificação estática do YAML do Compose e do JSON de exemplo, incluindo porta local, isolamento e limites do piloto.

O Compose entregue usa `postgres:16`. Esse container não foi executado nesta validação; o ensaio com PostgreSQL embedded não substitui a homologação do ambiente Docker/PostgreSQL 16 do operador. O instalador e os exemplos PowerShell também não foram executados no Windows.

## Comportamento abrangido

A integração mantém a importação RCS em `POST /v1/rcs/messages`, com corpo textual próprio, e a separação de modo em relação à API WhatsApp. O payload RCS fixa o canal; os dois ambientes não devem compartilhar fila, banco ou identidade de mensagem.

O adaptador usa remetente e destinatário RCS na Twilio e solicita callback de status por mensagem. A primeira versão envia texto e link sem fallback SMS/MMS. O recebimento do webhook valida a assinatura contra a URL pública configurada, incluindo a identificação da mensagem na query, e processa os status previstos pelo código. Recibos repetidos não devem criar outra entrega.

O piloto persiste a campanha, uma impressão digital do texto e da lista autorizados, o teto e o contador de chamadas. A reserva de uma chamada ocorre antes da submissão externa e não é devolvida quando o resultado é incerto. O Compose limita a instância a um worker, uma chamada por segundo e uma tentativa; o teto padrão é dez chamadas para uma lista de um a cinco números.

Os testes locais exercitam esses componentes e os cenários descritos nos arquivos de teste incluídos no incremento. A evidência de aprovação ou falha de cada suíte é o resultado efetivo em `test-summaries.txt`, não uma declaração de compatibilidade universal com o provedor.

## Validação externa ainda necessária

Não foram executadas chamadas reais à Twilio, Meta ou AWS. Nenhuma conta foi contratada, remetente foi aprovado, fila foi provisionada ou mensagem foi enviada por este trabalho.

A homologação do operador ainda precisa confirmar:

- Funcionamento do pacote no Windows, Docker Desktop e PostgreSQL 16, com a base anterior correta.
- Permissões e credenciais temporárias para a nova SQS Standard e sua DLQ, sem misturar os ambientes.
- Remetente RCS habilitado na conta Twilio e cobertura dos dispositivos, redes e destinatários autorizados.
- HTTPS público, encaminhamento do callback sem alterar query ou corpo, assinatura válida e atualização efetiva de status.
- Custos, capacidade liberada pelo provedor, comportamento operacional e recuperação de falhas no ambiente contratado.

`ACCEPTED` e `SENT` não comprovam entrega. A confirmação RCS depende de recibo autenticado de `DELIVERED` ou `READ`; leitura não é requisito para considerar uma entrega confirmada.

## Limite da conclusão

Este incremento entrega código e roteiro para um piloto RCS separado. Ele não constitui certificação de produção, de cobertura integral no Brasil nem de um milhão de entregas por dia. O teste anterior de um milhão em modo mock continua sendo evidência apenas daquele processamento simulado. Uma entrega RCS pequena também não valida volume sustentado.

WhatsApp e RCS permanecem duas instâncias e campanhas independentes. Não há roteamento automático de 500 mil mensagens por canal, consolidação automática dos resultados, fallback entre canais, recebimento de conversas, cards ou mídia nesta versão.
