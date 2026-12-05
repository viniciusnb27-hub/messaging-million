# Prontidão estática do pacote isolado — Cruzeiro Life

## Escopo e limite

Esta análise leu somente os arquivos versionados da composição, Dockerfiles,
variáveis de exemplo, proxy e healthcheck. Não executou Docker, Compose, VPS,
EVA, providers, Supabase, DNS ou chamadas HTTP. Ela não prova que a stack está
em execução, que o certificado foi emitido ou que a rota está disponível.

## Controles confirmados no pacote

| Controle                   | Evidência estática                                                                                                                                                                                     | Estado                                                                                           |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------ |
| Serviços do piloto         | `deploy/docker-compose.pilot.yml` declara somente `web` e `mock-api`, sem serviço de banco.                                                                                                            | Verde.                                                                                           |
| Isolamento de rede         | `mock-api` participa somente de `pilot-internal`, marcada `internal: true`; somente `web` entra também na rede externa `easypanel`.                                                                    | Verde para a topologia declarada.                                                                |
| Exposição                  | A composição usa `expose`, não `ports`; a única rota declarada é o host HTTPS do `web` pelo proxy existente.                                                                                           | Verde para a exposição declarada; a ausência de conflito de rota depende do host.                |
| Dados e providers          | `deploy/.env.pilot.example` fixa mocks, modos `fake` e `PROVISION_DRY_RUN=true`.                                                                                                                       | Verde para o exemplo; o arquivo real de ambiente continua pendente de inspeção redigida no host. |
| Encaminhamento interno     | `apps/web/nginx.conf` encaminha `/api/health` para `/health` do `mock-api` e preserva `/api/` para os fluxos do mock.                                                                                  | Verde.                                                                                           |
| Healthchecks               | Compose consulta `mock-api` em `127.0.0.1:8787/health`, aguarda sua saúde antes do `web` e verifica o `web` em `127.0.0.1`.                                                                            | Verde como definição estática.                                                                   |
| Verificação pós-publicação | `scripts/cruzeiro-life-pilot-vps-healthcheck.sh` exige HTTPS, ambos os containers saudáveis e os três providers declarados como fake.                                                                  | Verde como script somente-leitura; não foi executado.                                            |
| Contexto de build          | `.dockerignore` exclui arquivos `.env`, variáveis do piloto, dependências locais, resultados de testes, backups, diretórios gerados e metadados Git, sem excluir manifestos, lockfile ou código-fonte. | Verde após a correção estática.                                                                  |

## Correção do contexto Docker

Os Dockerfiles usam `COPY . .`; por isso, o contexto precisa ser filtrado antes
da construção. O `.dockerignore` agora exclui `.env`, `.env.*`,
`deploy/.env.pilot`, dependências, artefatos de teste, `validation/`, backups,
diretórios gerados e `.git`. A checagem estática confirma que `.env.local`, um
futuro `deploy/.env.pilot`, backups e dependências aninhadas são excluídos,
enquanto `package.json`, `pnpm-lock.yaml`, `pnpm-workspace.yaml` e fontes de
`apps/` e `packages/` permanecem no contexto.

Esta é uma prova estática do filtro, não inspeção de camada de imagem. A primeira
construção autorizada ainda deve revisar o contexto e os arquivos finais sem
exibir valores de ambiente.

## Pendências para uma execução isolada autorizada

1. decidir se `pnpm install --frozen-lockfile=false` nos Dockerfiles deve ser
   substituído por instalação imutável para tornar o build reproduzível a
   partir do `pnpm-lock.yaml` validado;
2. no host autorizado, criar `deploy/.env.pilot` fora de logs e confirmar os
   quatro modos fake, a rede `easypanel` e a inexistência de rota concorrente;
3. validar a composição e, somente após autorização, subir a stack isolada;
4. coletar health interno, homepage, `/api/health`, HTTPS/TLS e prova de que
   EVA/CRM não foram modificados.

Enquanto esses itens não forem comprovados, a composição é apenas um pacote
estático preparado para piloto sintético; ela não é um recibo de publicação ou
prontidão operacional.
