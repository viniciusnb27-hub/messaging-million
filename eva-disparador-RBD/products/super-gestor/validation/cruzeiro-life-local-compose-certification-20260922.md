# Certificação local da composição isolada — Cruzeiro Life

## Escopo

Foi iniciada somente uma composição temporária local com as imagens FAKE já
construídas. Ela continha `web` e `mock-api` em uma rede Docker marcada como
interna, sem Traefik, VPS, EVA, Supabase, provider externo ou porta publicada
no host.

O arquivo temporário apontou o `mock-api` para `deploy/.env.pilot.example`; o
arquivo real `deploy/.env.pilot` não foi criado.

## Resultado

| Gate             | Resultado                                                                                                                                                          |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Imagens          | Web `sha256:afc4ea89ad1313ed23e332057cd766a56c51b8f24c8134f3b2c0522f40ae625b`; mock API `sha256:670db3c289a0d2b6e933d7a3af7770b6b897f8a5b4f4d3310ca998b7b8fd7f9e`. |
| Serviços         | `web` e `mock-api` atingiram estado `healthy`.                                                                                                                     |
| Portas           | As duas unidades ficaram com `docker port` vazio; não houve publicação no host.                                                                                    |
| Homepage interna | O `web` respondeu HTTP 200 em `http://127.0.0.1/` dentro do container.                                                                                             |
| Proxy e health   | `http://127.0.0.1/api/health` pelo `web` retornou `status=healthy`, `mode=fake`, `fake-paglog`, `fake-signature` e `fake-mobimedical`.                             |
| Encerramento     | Containers, rede interna e arquivo temporário foram removidos ao final.                                                                                            |

## Limites

Esta certificação comprova apenas o caminho local e isolado das imagens. Ela
não testa rota pública, DNS, TLS, Traefik, VPS, Supabase persistente, RLS,
providers reais ou qualquer efeito externo. As imagens locais foram mantidas;
nenhum container permaneceu em execução.
