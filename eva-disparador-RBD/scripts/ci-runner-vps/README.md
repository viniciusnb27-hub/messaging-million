# Runner de CI na VPS (self-hosted, `eva-ci`)

Três runners do GitHub Actions isolados para os jobs de CI que rodam
`supabase start`: `quality_core_db` e `patient-native-auth-protocol` do
`ci.yml` e `db-local` do `eva-v11-db-local.yml`. As outras lanes do
`quality_core` (static, contracts, e2e, image) ficam no GitHub em paralelo. O `deploy-production.yml` e as demais
workflows continuam no GitHub.

Instalado em `~/eva-ci-runner/` na VPS, projeto compose `eva-ci`.

## Como funciona

No Docker do host, cada runner N (1 a 3) é um par de containers, com rede e
volumes próprios, todos com prefixo `eva-ci`:

- `eva-ci-dind-N-1`: Docker só de CI (`docker:29-dind`, `privileged`), rede
  `eva-ci_ci-N`. Limite: 4 vCPU, 12 GB, sem swap, prioridade de CPU baixa e
  primeiro alvo do OOM killer. No total, 12 dos 16 vCPU; sobram 4 para
  produção mesmo com os três ocupados.
- `eva-ci-supervisor-N-1`: sem privilégio e sem rede; fala só com o socket do
  seu dind. Nunca vê o socket do Docker de produção.

Um dind por runner porque o `supabase start` usa portas fixas.

Dentro do dind, o supervisor sobe **um container de runner novo por job**
(`eva-ci-job`). Ao fim do job o runner sai, e o container é apagado. Antes e
depois de cada job, inclusive em falha, cancelamento ou container morto, ele
remove containers, volumes e redes do Docker de CI e esvazia o `_work`; só fica
o cache de ferramentas (`_work/_tool`).

- Limpeza diária: imagens sem uso com mais de 24h, build cache com mais de 24h
  e volumes órfãos (só no dind).
- Se o disco do host passar de 80%, apaga todas as imagens de CI sem uso.
- Logs limitados a 3 x 10 MB por container.
- `restart: unless-stopped`: volta sozinho depois de reboot ou falha.
- Cada runner se registra uma vez (`eva-ci-vps-1` a `-3`). Quem troca a cada job é o
  container, não o registro: o modo `--ephemeral` do GitHub exigiria deixar na
  VPS um token com permissão de administração do repositório.
- Ociosos, os três gastam cerca de 1 GB de RAM e quase nada de CPU. Eles não
  param sozinhos: quem percebe que há fila é o próprio runner esperando. Para
  desligar e ligar, use os comandos abaixo.

Risco que fica: o dind precisa de `privileged`, então código de PR que roda nele
tem poder de root no host. Aceitável só porque o repositório é privado e só
colaboradores abrem PR. Nunca habilite PR de fork nem use este runner para
deploy.

## Escolher onde o CI roda

- `EVA_CI_RUNNER=self-hosted` (variável do repositório): os jobs pesados vão
  para a VPS.
- Sem a variável (ou com outro valor): `ubuntu-24.04` do GitHub, como antes.
- Ao disparar à mão (`workflow_dispatch`), o input `runner` escolhe por
  execução: `auto` segue a variável, `self-hosted` ou `github-hosted` forçam.

```bash
gh variable set EVA_CI_RUNNER -b self-hosted -R YattaTecnologiaTI/eva-disparador
```

```bash
gh variable delete EVA_CI_RUNNER -R YattaTecnologiaTI/eva-disparador
```

Jobs que já estavam na fila esperando a VPS precisam de "Re-run" depois de
apagar a variável.

## Comandos na VPS

```bash
bash ~/eva-ci-runner/ci-runner.sh status
```

```bash
bash ~/eva-ci-runner/ci-runner.sh logs 1
```

Desligar (mantém registro e cache) e ligar de novo:

```bash
bash ~/eva-ci-runner/ci-runner.sh off
```

```bash
bash ~/eva-ci-runner/ci-runner.sh on
```

## Instalar do zero

Copie a pasta `scripts/ci-runner-vps` para `~/eva-ci-runner` na VPS. Depois, do
PC (com `gh` logado e SSH para a VPS), o token vai direto para a VPS sem
aparecer na tela; ele vale 1 hora e é usado uma vez:

```bash
gh api -X POST repos/YattaTecnologiaTI/eva-disparador/actions/runners/registration-token --jq .token | ssh eva-vps 'bash ~/eva-ci-runner/ci-runner.sh register'
```

Pelo Termius, sem SSH no PC: gere o token no PC com
`gh api -X POST repos/YattaTecnologiaTI/eva-disparador/actions/runners/registration-token --jq .token`
e, na VPS, rode `bash ~/eva-ci-runner/ci-runner.sh register`. Digite o token e
tecle Enter (não cole: o Termius insere `^[[200~`).

Para mudar limites, copie `.env.example` para `.env`, edite e rode `on`.

## Remover tudo

Na VPS (containers, volumes, rede e imagens do projeto `eva-ci`; nada de
produção):

```bash
bash ~/eva-ci-runner/ci-runner.sh uninstall && rm -rf ~/eva-ci-runner
```

No PC, apague a variável (comando acima) e tire os 3 runners da lista do GitHub (um DELETE por ID):

```bash
gh api repos/YattaTecnologiaTI/eva-disparador/actions/runners --jq '.runners[] | "\(.id) \(.name)"'
```

```bash
gh api -X DELETE repos/YattaTecnologiaTI/eva-disparador/actions/runners/ID
```
