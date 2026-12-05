# Handoff de implantação do coletor Aiqfome na EVA

Atualizado em 03/10/2026. Este pacote deixa código, pacote de host e workflow
restrito preparados localmente. Nenhum deploy, segredo remoto, instalação em
host ou timer foi executado nesta preparação.

## Escopo real

O coletor versionado observa metadados públicos do catálogo Aiqfome: cidades,
estabelecimentos, status e horário. Ele não acessa a área autenticada, não
importa contatos e não lê nem cria registros de `crm_leads`. Portanto, este
handoff prepara a integração de catálogo que existe no repositório; não prova
que todos os leads estejam sendo lidos. Para ingestão de leads ainda é preciso
identificar uma fonte autorizada de leads e seu contrato/API, autenticação,
campos permitidos, paginação, cursor, exclusões, deduplicação e retenção.

O canário é cumulativo: no SQLite persistido, admite no máximo duas cidades e
vinte estabelecimentos por cidade. O código não cresce esse conjunto em noites
seguintes. O catálogo completo exige promoção explícita no código/CLI e um ACK
separado; o timer instalado permanece em `--canary`.

## O que já está preparado

- O workflow manual `Package EVA Aiqfome host release` empacota somente um SHA
  integral que esteja em `origin/main`, gera SHA-256 externo e publica um
  artefato de host sem credenciais.
- `nightly-host-setup.sh` oferece preflight de leitura e instalação inicial
  controlada de conta, arquivos e units. Ele valida o pacote, o proprietário,
  os checksums e as units; falha fechado se o SHA ou as units já estiverem
  instalados. Em erro durante `--apply`, remove os recursos que criou; nunca
  habilita nem inicia timer/serviço.
- O workflow `Deploy EVA production release` tem o manifesto estreito
  `aiqfome_catalog_status_20261003`, limitado à Function
  `aiqfome-integration-status`, sem migrations, frontend ou mudanças no host.
  A abertura da trava de ingestão é uma entrada explícita, separada e desligada
  por padrão.
- Segredos e ACKs estão vazios nos exemplos e os arquivos preenchidos são
  ignorados pelo Git.

## Pré-requisitos que precisam existir na hora da implantação

1. As alterações aprovadas precisam estar em `origin/main`; os dois workflows
   só aceitam um SHA integral idêntico ao `main` atual. As alterações deste
   checkout ainda não foram commitadas ou publicadas.
2. Selecionar um host Linux com systemd e registrar seu responsável, acesso,
   capacidade, backup e retenção do SQLite/outbox/snapshots. O pacote não cria
   backup remoto nem define retenção de dados por conta própria.
3. Registrar no cofre a referência da autorização do cliente que você informou
   e confirmar quais campos e frequência ela cobre. O workflow pede esse
   identificador para auditoria. Use o
   [template de autorização do canário](aiqfome-canary-authorization-template.md)
   no sistema corporativo aprovado; ele não cria consentimento por si só.
4. Criar um segredo compartilhado aleatório de 32 bytes (64 hex minúsculos),
   fora do Git. O mesmo valor precisa ir para o secret
   `AIQFOME_CATALOG_SYNC_SECRET` do ambiente GitHub `production` e para o arquivo
   privado do host. O preflight imprime apenas o SHA-256 desse valor e o
   workflow compara a impressão digital com o secret do GitHub antes do deploy.
5. Usar o token Supabase já configurado no ambiente GitHub `production`. Não
   adicionar chave Supabase ao host: o worker usa somente a Function de ingestão
   com segredo interno.

## Sequência de implantação

### 1. Gerar o artefato de host

Depois que o commit aprovado estiver em `main`, copie seu SHA integral de 40
caracteres e execute Actions → `Package EVA Aiqfome host release`, informando
esse SHA. O workflow confere igualdade com `origin/main`, constrói o arquivo e
anexa `SHA256SUMS`. Baixe os dois arquivos do artefato
`eva-aiqfome-worker-<SHA>`.

No novo host, valide a soma do arquivo e extraia como root para um diretório
separado do destino de instalação. Exemplo, com os arquivos do artefato no
diretório atual. Compare também o SHA-256 calculado abaixo com o valor de
`Archive SHA-256` no resumo do workflow do GitHub; a soma que viaja dentro do
artefato sozinha não autentica o arquivo:

```bash
sha=<SHA-integral-de-40-caracteres>
archive="eva-aiqfome-worker-$sha.tar.gz"
sha256sum --check SHA256SUMS
actual_archive_sha256="$(sha256sum "$archive" | cut -d ' ' -f 1)"
test "$actual_archive_sha256" = '<Archive-SHA-256-do-resumo-do-workflow>'
package_root="/var/tmp/eva-aiqfome-packages/$sha"
sudo install -d -o root -g root -m 0755 "$package_root"
sudo tar --no-same-owner -xzf "$archive" -C "$package_root"
sudo chown -R root:root "$package_root"
sudo chmod -R go-w "$package_root"
```

### 2. Preparar o host sem iniciar

Execute primeiro o preflight e depois a instalação. O estado final esperado é
timer desabilitado/inativo e serviço parado:

```bash
sudo bash "$package_root/scripts/aiqfome/nightly-host-setup.sh" --preflight \
  --source-root "$package_root" --expected-sha "$sha"
sudo bash "$package_root/scripts/aiqfome/nightly-host-setup.sh" --apply \
  --source-root "$package_root" --expected-sha "$sha"
systemctl is-enabled eva-aiqfome-nightly.timer || true
systemctl is-active eva-aiqfome-nightly.timer || true
systemctl is-active eva-aiqfome-nightly.service || true
```

Edite `/etc/eva/aiqfome-nightly.env` mantendo owner `root:eva-aiqfome` e modo
`0640`. Preencha somente depois da autorização operacional:

```dotenv
AIQFOME_NIGHTLY_BRIDGE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/aiqfome-catalog-sync
AIQFOME_NIGHTLY_SOURCE_ACK=PUBLIC_NIGHTLY_COLLECTION_APPROVED
AIQFOME_NIGHTLY_BRIDGE_ACK=ADDITIVE_CATALOG_DELIVERY_APPROVED
AIQFOME_NIGHTLY_FULL_SCOPE_ACK=
AIQFOME_CATALOG_SYNC_SECRET=<mesmo-segredo-hexadecimal-guardado-no-GitHub>
```

Gere o valor fora do repositório (por exemplo, `openssl rand -hex 32`), copie-o
diretamente para os dois gestores de segredo e não o inclua em ticket, log ou
arquivo versionado. Reexecute o preflight no pacote instalado:

```bash
sudo bash "$package_root/scripts/aiqfome/nightly-host-setup.sh" --preflight \
  --source-root "$package_root" --expected-sha "$sha"
```

Só prossiga se indicar
`HOST_ENV=canary-ready`. Copie também o valor `AIQFOME_HOST_SECRET_SHA256`
exibido, nunca o segredo. O workflow compara essa impressão digital com o
secret do ambiente `production`, bloqueando o deploy se as cópias não
coincidirem.

### 3. Publicar a Function e abrir a ingestão do canário

No ambiente GitHub `production`, configure o secret
`AIQFOME_CATALOG_SYNC_SECRET` com o valor compartilhado. Faça dispatch de
`Deploy EVA production release` com estes campos:

| Campo                             | Valor                                                 |
| --------------------------------- | ----------------------------------------------------- |
| `release_sha`                     | Mesmo SHA integral aprovado e em `origin/main`        |
| `edge_manifest`                   | `aiqfome_catalog_status_20261003`                     |
| `apply_migrations`                | `false`                                               |
| `preview_migrations`              | `false`                                               |
| `deploy_edge_functions`           | `true`                                                |
| `deploy_application`              | `false`                                               |
| `mutate_runtime_environment`      | `false`                                               |
| `rotate_scheduler_secret`         | `false`                                               |
| `retire_private_llm`              | `false`                                               |
| `configure_clinic_patient_return` | `false`                                               |
| `activate_aiqfome_catalog_canary` | `true`, depois do host staged e autorizado            |
| `aiqfome_activation_confirmation` | `ENABLE_AIQFOME_CATALOG_CANARY`                       |
| `aiqfome_authorization_reference` | Referência real do contrato/consentimento             |
| `aiqfome_activation_reason`       | Motivo auditável, entre 8 e 300 caracteres            |
| `aiqfome_host_release_sha`        | Mesmo SHA validado pelo preflight e instalado no host |
| `aiqfome_host_secret_sha256`      | `AIQFOME_HOST_SECRET_SHA256` impresso pelo preflight  |
| `aiqfome_host_confirmation`       | `AIQFOME_HOST_STAGED_TIMER_DISABLED`                  |

O workflow publica somente `aiqfome-integration-status` por manifesto. Não há
migration Aiqfome neste release. O gate da Function passa a aceitar ingestão,
mas nenhum processo é iniciado pelo workflow. O artefato de recibo não contém
o segredo.

### 4. Executar uma vez e revisar antes do timer

Dentro de `00:00–06:00 America/Sao_Paulo`, inicie somente uma execução manual do
service (o timer continua desligado):

```bash
sudo systemctl start eva-aiqfome-nightly.service
sudo systemctl status eva-aiqfome-nightly.service --no-pager
sudo journalctl -u eva-aiqfome-nightly.service --since today --no-pager
sudo -u eva-aiqfome /opt/eva-aiqfome/releases/$sha/scripts/aiqfome/nightly-catalog-worker.py \
  status --state /var/lib/eva-aiqfome-nightly
```

Confira exit status, recibos, confirmações idempotentes, contagem acumulada
(até 2 cidades/20 lojas por cidade), linhas recebidas no backend e ausência de
revisões inesperadas. Confirme reconciliação e política de backup/retention com
o responsável pelo host. Só então a pessoa responsável decide se executa:

```bash
sudo systemctl enable --now eva-aiqfome-nightly.timer
```

## Parada e situação observada

Para interromper a coleta, desabilite/parar o timer e pare o service. Feche
também `AIQFOME_CATALOG_SYNC_ENABLED` no Supabase para rejeitar novas escritas;
fechar só o host deixa a Function apta a receber escritas de qualquer emissor
que conheça o segredo.

A última evidência remota registrada no repositório é de 02/10/2026: três
migrations Aiqfome aplicadas, Functions ativas e nenhum catálogo ou lead
Aiqfome observado. Não houve nova consulta remota nesta preparação. O status
`collectionWorkerState` permanece `NOT_OBSERVED` até receber um heartbeat; o
deploy por si só não comprova coleta, cobertura completa nem leitura de leads.
