# Build local da composição isolada — Cruzeiro Life

## Escopo

Build local das imagens definidas em `deploy/docker-compose.pilot.yml`, usando
somente as variáveis `fake` de `deploy/.env.pilot.example`. Nenhuma stack foi
iniciada, nenhuma porta foi publicada e nenhum VPS, EVA, Supabase, provider ou
banco foi acessado.

Para não criar `deploy/.env.pilot`, o build usou um override temporário que
apontou o `mock-api` para o arquivo de exemplo. O override foi removido após a
composição ser carregada; o arquivo real `deploy/.env.pilot` continua ausente.

## Resultado

| Unidade  | Imagem local criada                                   | Identificador local                                                       |
| -------- | ----------------------------------------------------- | ------------------------------------------------------------------------- |
| Web      | `yatta-super-gestor-pilot-build-fake-web:latest`      | `sha256:afc4ea89ad1313ed23e332057cd766a56c51b8f24c8134f3b2c0522f40ae625b` |
| Mock API | `yatta-super-gestor-pilot-build-fake-mock-api:latest` | `sha256:670db3c289a0d2b6e933d7a3af7770b6b897f8a5b4f4d3310ca998b7b8fd7f9e` |

O Docker local disponível era 29.7.2, com Compose 5.4.0. A construção recebeu
o contexto filtrado por `.dockerignore` e concluiu para as duas unidades.

## Limites desta evidência

- `docker compose build` não cria containers; a inspeção após o término não
  encontrou containers com o nome do projeto de build.
- Healthchecks, homepage, `/api/health`, TLS e rota pública não foram
  exercitados, pois exigem iniciar a stack e são gates separados.
- As imagens locais não constituem publicação, deploy ou prova de que EVA/CRM
  permaneceu inalterada em um host remoto.
- A composição continua sendo piloto sintético: os providers permanecem em
  modo `fake` e não houve comando de pagamento, assinatura, telemedicina ou
  notificação externa.
