# Conferência do pacote para GitHub

Data: 04/12/2026.

## Composição

1. `messaging-million-0.1.0.zip`: aplicação original.
2. `messaging-million-diagnostico-hotfix.zip`: correção SQL, teste de carga com KeepAwake e ferramentas de diagnóstico.
3. `messaging-million-piloto-meta.zip`: controles de piloto Meta, scripts, testes e migração V2.
4. `messaging-million-rcs-twilio.zip`: adaptador RCS, ambiente separado, testes e migração V3.

As precondições, hashes anteriores e hashes novos dos manifests foram conferidos antes de aplicar cada incremento. Foram aprovadas 63 verificações de pré-requisitos/arquivos dos incrementos Meta e RCS. O código Java, os testes e as migrações finais foram preservados sem mudanças adicionais. A origem e os hashes dos 56 arquivos em `src/` estão em `consolidacao-origem.json`.

## Ajustes desta distribuição

- Atualização do README para apontar a versão consolidada e os ambientes de homologação.
- Guia `GITHUB.md` para primeiro commit e execução local.
- Regras `.gitignore` e `.dockerignore` ampliadas para os arquivos gerados e configurações locais.
- Workflow de testes Maven para GitHub Actions, ainda não executado.
- Evidências anteriores organizadas em `docs/validacao-historica/`.
- Exclusão do JAR antigo, anterior aos patches, e dos instaladores de incrementos já aplicados.

O número Maven continua `0.1.0`, conforme o código recuperado. Esta consolidação não declara uma nova versão funcional nem altera o comportamento da aplicação.

## Verificação nesta preparação

Foram verificadas a cadeia dos patches, a integridade dos arquivos, a estrutura do projeto, os exemplos JSON, os YAMLs, a inclusão de exemplos de ambiente no Git e a exclusão de configurações locais e backups. Foi realizada busca por padrões de credenciais; não foram identificadas credenciais reais nos arquivos recuperados. Os valores de demonstração no Compose local permanecem identificados como locais.

**A suíte Maven e os containers não foram executados novamente:** este ambiente possui Java 21 runtime, mas não JDK/javac, Maven, Docker ou PowerShell disponíveis. Os resultados em `validacao-historica/` pertencem às execuções anteriores, descritas nos próprios relatórios; não são resultados novos desta preparação. O workflow e os comandos de verificação estão incluídos para execução no ambiente adequado.

## Estado funcional e pendências

Disponível em código: API, persistência PostgreSQL, outbox, fila local/SQS, limitação de taxa, retries, idempotência, status por campanha, integração direta Meta, RCS Twilio, webhooks e pilotos restritos.

O ensaio de um milhão de mensagens apresentado pelo operador usou mock/local e não comprovou um milhão de entregas reais. Ainda faltam homologação externa dos provedores e comprovação de operação sustentada. A distribuição não inclui credenciais, números registrados nem configuração ativa de envio real.

Não implementado nesta base: painel web de campanhas, integração com a Eva, novo fluxo de telemedicina, roteamento automático entre cinco BMs e fallback entre canais. O RCS e o WhatsApp têm ambientes separados. A Meta direta não depende de assinatura 360dialog.

Este pacote foi preparado para versionamento e continuidade do desenvolvimento. Nenhum repositório remoto foi criado ou atualizado por esta preparação.
