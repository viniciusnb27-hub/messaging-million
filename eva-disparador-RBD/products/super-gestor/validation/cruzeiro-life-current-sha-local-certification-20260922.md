# Recertificação local do candidato atual — Cruzeiro Life

## Candidato e escopo

A recertificação usou o commit `19c19f014995572fe14d8a7e18ca129f4f060ca6`
(`19c19f014995`), que era a `main` local no início desta execução. O build e a
subida ocorreram somente no Docker local, usando `.dockerignore` e variáveis
FAKE de `deploy/.env.pilot.example`.

Para impedir exposição, a composição temporária continha somente `web` e
`mock-api`, em uma rede Docker `internal: true`, sem Traefik, rede
`easypanel`, portas publicadas ou arquivo `deploy/.env.pilot`. As imagens
resultantes foram:

| Unidade  | Tag                                                               | ID da imagem                                                              |
| -------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------- |
| Web      | `yatta-super-gestor-pilot-candidate-19c19f014995-web:latest`      | `sha256:6675889d5215bbba053946d55e1ddd0ec187e5b4b106dce97d3d97a510fdc0f2` |
| Mock API | `yatta-super-gestor-pilot-candidate-19c19f014995-mock-api:latest` | `sha256:2df0ae6285e5323b8fb8e8b9401953fe5c8bd1d3d9a40b03f5b35616894633a4` |

O Docker local era `29.7.2` e o Docker Compose `v5.4.0`.

## Gates comprovados

| Gate                      | Evidência                                                                                                                                                             |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Build isolado             | As duas imagens do candidato foram reconstruídas com sucesso. O contexto de build aplicou `.dockerignore`; a instalação confirmou o lockfile do pnpm atualizado.      |
| Saúde                     | `web` e `mock-api` alcançaram `healthy`.                                                                                                                              |
| Exposição                 | `docker port` não retornou portas para nenhuma unidade. Ambas ficaram somente na rede `yatta-super-gestor-pilot-candidate-cert_pilot-internal`, sem rede `easypanel`. |
| Aplicação                 | A homepage respondeu HTTP `200` em `http://127.0.0.1/` dentro de `web`.                                                                                               |
| Health pelo proxy         | `http://127.0.0.1/api/health` respondeu `status=healthy` e `mode=fake`.                                                                                               |
| Guardrails dos provedores | O health declarou `fake-paglog`, `fake-signature` e `fake-mobimedical`. Nenhum provedor foi contatado.                                                                |
| Limpeza                   | Ao final, os dois containers, a rede interna e os arquivos Compose temporários foram removidos. `deploy/.env.pilot` permaneceu ausente.                               |

## Limites

Esta evidência não testa ou altera VPS, EVA, DNS, TLS, Traefik, Supabase,
RLS, banco persistente, credenciais ou provedores externos. As imagens locais
foram preservadas como artefatos do candidato; não há stack local em execução.
