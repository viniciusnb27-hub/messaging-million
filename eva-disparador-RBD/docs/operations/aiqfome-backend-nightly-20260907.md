# Aiqfome — backend incremental noturno

## Escopo e estado

Preparação local solicitada em 7 de setembro de 2026. **Produção não alterada;
agendamento e coleta recorrente não ativados.** Esta mudança evolui o catálogo
privado e seu enriquecimento aditivo. Não cria clientes ou leads no CRM, não
substitui a base existente e não habilita campanhas ou mensagens.

O objetivo é descobrir novos estabelecimentos e manter observações recentes
de forma gradual, fora das requisições da aplicação. A ligação com registros
da base existente continua exigindo referência autorizada e identidade exata;
nomes semelhantes não autorizam associação automática.

## Política noturna

| Controle             | Política preparada                                                              |
| -------------------- | ------------------------------------------------------------------------------- |
| Fuso                 | `America/Sao_Paulo`, independente do fuso do servidor                           |
| Janela               | De 00:00 até antes de 06:00; início à meia-noite é a premissa adotada           |
| Concorrência pública | Um único fluxo, inclusive descoberta e retries                                  |
| Ritmo                | Intervalo mínimo de 5 segundos entre tentativas                                 |
| Orçamento            | Até 3.600 tentativas HTTP por noite, incluindo fonte, entrega, falhas e retries |
| Continuidade         | Fila persistente; pendências passam para a noite seguinte                       |
| Novidades            | Descoberta de cidades/lojas e prioridade para lojas nunca observadas            |
| Atualização antiga   | Rotação por antiguidade, sem recriar o lote inteiro                             |
| Sobrecarga           | Cooldown persistido em 429 e circuito em bloqueios de acesso                    |
| Histórico            | Capturas e observações versionadas; sem sobrescrever snapshots anteriores       |

O teto teórico de seis horas a cada cinco segundos é 4.320 tentativas, antes de
latência, pausas e erros. O orçamento inclui também as entregas ao backend; o
envio concorre com a coleta no mesmo fluxo limitado. Portanto
as 21.856 URLs do lote histórico **não serão todas revisitadas toda noite**;
a cobertura se renova ao longo de vários ciclos. Não há promessa de que um
estabelecimento novo será descoberto no mesmo dia em que surgir no site.

`CLOSED` observado de madrugada significa indisponibilidade naquele momento,
não encerramento definitivo da empresa. Ausência em uma página de cidade não
exclui um registro. Dados desconhecidos continuam `UNKNOWN`.

## Separação de responsabilidades

O processo de coleta independente mantém a fila e o journal/outbox local.
Somente ele consulta as páginas públicas. O endpoint interno recebe metadados
validados e executa transações curtas; não percorre cidades nem aguarda páginas
da fonte dentro de uma requisição da EVA.

O banco preserva o catálogo privado, as observações e o overlay de enriquecimento.
As tabelas não possuem caminho de escrita para CRM, campanhas, WhatsApp, email
ou financeiro. Quando uma referência de base não tem identidade exata e única,
o resultado é ausência de correspondência ou revisão, nunca escrita na base.

Uma confirmação de envio incerta deve ser repetida com a mesma identidade de
observação/recibo. O outbox só pode ser confirmado depois de resposta estritamente
validada; respostas genéricas ou malformadas não contam como entrega.

## Implantação futura — decisão separada

1. Selecionar apenas os arquivos desta mudança em uma branch atual; não fazer
   merge global da branch histórica nem incluir dados brutos/arquivos de transferência.
2. Certificar o SHA candidato: testes de worker, endpoint, banco e concorrência,
   checks de qualidade, revisão de migrations e compatibilidade.
3. Reconciliar a história remota antes de aplicar SQL. Estes rascunhos locais
   não são autorização para reaplicar uma migration já registrada em produção.
4. Implantar funções e worker **desligados**. Configurar segredos fora do Git e
   limitar recursos do processo independente; não compartilhar o processo web.
5. Confirmar autorização de fonte, finalidade, retenção, campos, namespace de
   base e responsável pela revisão. O adaptador da base deve ser explicitamente
   identificado; a referência opaca não identifica por si só um banco de clientes.
6. Fazer canário autorizado e limitado, verificar recibos de persistência e
   idempotência, preservar o estado anterior e só depois autorizar o timer diário.

Nenhum timer, cron, automação do Codex, serviço de produção ou segredo deve ser
ativado apenas por este documento. A solicitação atual é preparar código sem
mexer em produção.

## Verificação desta entrega

Comandos reproduzíveis, sem fonte pública nem banco remoto:

```sh
python3 scripts/aiqfome/test-nightly-catalog-worker.py
python3 scripts/aiqfome/verify-backend-local.py
pnpm exec vitest run tests/unit/aiqfome-catalog-contract.test.ts tests/unit/aiqfome-handlers.test.ts tests/unit/yatta-lab-task-capsule.test.ts
pnpm run typecheck
```

O teste SQL exige a imagem PostgreSQL Supabase já presente localmente. Usa
`--pull never`, rede `none`, nenhuma porta exposta e um container descartável
identificado por label; não reutiliza o banco compartilhado da EVA. O harness
também executa o caminho Python → handler TypeScript → RPC SQL → overlay, com
dados sintéticos, teste de repetição e negação de origem de navegador.

Resultados, hashes e limitações ficam no recibo
`.artifacts/aiqfome-backend-20260907/verification-receipt.json`.
Foram verificadas 90 asserções unitárias TypeScript (incluindo duas da cápsula),
18 testes do worker, 52 asserções pgTAP e cenários RPC/concurrency/integrados.
Typecheck e formatação dos arquivos afetados passaram.

O Business OS completo passou em uma cópia isolada **somente de código**, com os
mesmos arquivos desta entrega e sem os dados brutos de aquisição. No checkout
de pesquisa, o índice de transferência gerado ainda não obedece ao Prettier;
seu hash foi preservado deliberadamente. O pacote de código não deve incluir
esse índice nem snapshots. Nenhuma regra de formatação ou pipeline foi reduzida.
A cópia de validação reutilizou as dependências locais via symlink, com aviso
explícito do pnpm sobre a localização da workspace; não houve reinstalação.

Isto não é uma certificação remota de release: não há commit candidato, PR/CI,
migração remota, deploy, timer instalado ou validação de desempenho em produção.
A branch de pesquisa precisa de integração seletiva na main atual; o adaptador
da base e seus namespaces reais precisam ser identificados e homologados.

Guia do worker, opt-ins e templates:
[nightly-README.md](../../scripts/aiqfome/nightly-README.md).
