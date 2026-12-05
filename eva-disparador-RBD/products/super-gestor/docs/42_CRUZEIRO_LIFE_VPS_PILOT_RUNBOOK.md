# Cruzeiro Life — preparação de piloto no VPS

Este runbook se aplica somente ao piloto isolado definido em
`deploy/docker-compose.pilot.yml`. Ele não autoriza mudança na EVA, CRM,
providers, DNS ou banco remoto.

> **Nota.** Este piloto é de **demonstração** (mock-api e dados inventados) e
> agora usa o domínio de `PILOT_HOST` em `deploy/.env.pilot`, não mais o do EVA
> Flow. O ambiente de testes da Luto com **banco de verdade** está em
> `docs/48_CRUZEIRO_LIFE_AMBIENTES.md` (`deploy/docker-compose.luto.yml`).

## Certificação local reprodutível FAKE

Antes de qualquer etapa de VPS, a composição temporária local pode ser
reconstruída e certificada com:

```bash
CONFIRM_LOCAL_FAKE_PILOT=I_CONFIRM_FAKE_ONLY pnpm pilot:certify:local:fake
```

O comando aceita somente um checkout Git limpo, contexto Docker com socket Unix
local, as imagens-base locais `node:22-alpine` e `nginx:1.27-alpine`, e
`deploy/.env.pilot.example`. Ele não baixa imagens: se uma base estiver ausente,
falha antes do build. Também recusa `deploy/.env.pilot`, `APP_ENV=production`,
contextos Docker externos e qualquer configuração que não declare Paglog,
assinatura, MobiMedical, notificações e mocks como `fake`.

Ele cria apenas `web` e `mock-api` em rede temporária `internal: true`, sem
Traefik, `easypanel` ou portas do host. Confirma a homepage e `/api/health`,
exige saúde das duas unidades e remove containers, rede e Compose temporário ao
terminar, inclusive em falha ou interrupção. Não substitui os gates de
Supabase/RLS, VPS, DNS, TLS ou providers.

## Pré-publicação

No diretório do piloto, registrar evidência redigida destes itens antes de
ativar a stack:

1. O checkout está no commit aprovado e sem alterações inesperadas.
2. `docker compose --env-file deploy/.env.pilot -f deploy/docker-compose.pilot.yml config --quiet` retorna sucesso.
3. `deploy/.env.pilot` existe e mantém `PAGLOG_MODE`, `MOBIMEDICAL_MODE`,
   `SIGNATURE_MODE` e `NOTIFICATION_MODE` em `fake`; não exibir os valores do
   arquivo.
4. A rede externa `easypanel` existe e o serviço de proxy atual permanece
   saudável. Esta é apenas uma inspeção: não alterar configuração do proxy.
5. A URL do piloto está autorizada e resolve para o host correto antes de
   solicitar certificado.

## Ativação isolada

Após todos os itens anteriores estarem comprovados, a única ativação prevista
para o piloto é:

```bash
docker compose --env-file deploy/.env.pilot -f deploy/docker-compose.pilot.yml up -d --build
```

Ela cria somente `web`, `mock-api` e a rede interna do projeto
`yatta-super-gestor-pilot`. As portas das duas unidades ficam internas; a rota
HTTPS é entregue pelo proxy já existente.

## Verificação de saúde

O verificador é somente-leitura e não escreve em banco nem chama providers:

```bash
PILOT_URL=https://<dominio-autorizado> bash scripts/cruzeiro-life-pilot-vps-healthcheck.sh
```

Ele exige que `web` e `mock-api` estejam `healthy`, que a homepage responda
HTTP 200 e que `/api/health` declare os três providers em modo `fake`.

## Smoke pós-subida

Depois do healthcheck, executar somente a verificação de leitura abaixo:

```bash
PILOT_URL=https://<dominio-autorizado> pnpm pilot:cruzeiro:vps:smoke
```

Além do healthcheck, ela exige HTTP 200 para homepage, clientes, vendas,
produtos, contratos e segunda via. Também confirma que `web` e `mock-api` não
possuem portas publicadas no host e que o `mock-api` não está ligado à rede
externa `easypanel`. O script não inicia, interrompe, reconstrói ou reconfigura
nenhum serviço.

## Evidência de backup do piloto

Este piloto não possui banco persistente próprio: utiliza `mock-api` e dados
sintéticos. A evidência de recuperação do piloto é o snapshot da configuração,
não um dump de EVA ou de qualquer banco externo:

1. Registrar o SHA do checkout e o hash do compose.
2. Registrar os IDs/digests das imagens `web` e `mock-api`.
3. Registrar somente os nomes das chaves de `deploy/.env.pilot` e seus modos
   `fake`; nunca copiar valores ou secrets para o relatório.
4. Manter a prova de backup/restauração do Supabase do produto em gate separado;
   ela não é substituída por este piloto demonstrativo.

## Rollback limitado

Se uma verificação falhar, interromper apenas a stack isolada:

```bash
docker compose --env-file deploy/.env.pilot -f deploy/docker-compose.pilot.yml down
```

Não remover a rede `easypanel`, não reiniciar Traefik, não alterar rotas de EVA
ou CRM, e não executar `docker system prune`. Depois do rollback, reter os logs
e a evidência de health para diagnóstico antes de uma nova ativação.
