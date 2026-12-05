# Carga MobiMedical (licitação)

Testes de capacidade do portal MobiMedical. Relatório e números:
[docs/licitacao/mobimedical/capacidade-e-escalabilidade.md](../../../docs/licitacao/mobimedical/capacidade-e-escalabilidade.md).

**Só na homologação** (`tvgxoxlpdpwxbndlncdy`). Os SQL recusam qualquer banco sem o marcador
`eva-homolog:tvgxoxlpdpwxbndlncdy` no Vault; o `k6/lib.js` recusa a URL da produção. Nada aqui
chama WhatsApp, Asaas ou LSX: o OTP e o Asaas são simulados.

| Arquivo                 | O que faz                                                                                         |
| ----------------------- | ------------------------------------------------------------------------------------------------- |
| `sql/10_funcoes.sql`    | Trava e funções do schema `carga` (ids `c4a0…`, CPF `8…`, telefones `55419 1…`).                  |
| `sql/20_volume.sql`     | `carga.gerar(de, ate, meses)` (titulares, vidas, contratos, faturas, Asaas) e `carga.sessoes`.    |
| `sql/30_medir.sql`      | Tempo de banco por RPC (`carga.medir`), webhook (`carga.medir_webhook`), compra (`medir_compra`). |
| `sql/90_limpar.sql`     | Apaga tudo o que a carga criou e o schema `carga`.                                                |
| `k6/bff-portal.js`      | BFF do portal (container da imagem de produção) contra o Supabase simulado.                       |
| `k6/supabase-portal.js` | Login GoTrue + 5 RPCs do portal no Supabase real da homologação.                                  |
| `k6/supabase-rpc.js`    | Só RPCs (tokens reusados), na taxa do perfil.                                                     |
| `sim/supabase-sim.mjs`  | Supabase simulado com latência fixa (`SIM_LATENCY_MS`).                                           |
| `subir-bff.sh`          | Sobe simulador + BFF numa rede docker interna, sem porta publicada, CPU limitada.                 |
| `rodar-bff.sh`          | Matriz do BFF (`1x:200 20x:200 20x:5 rampa:5` = perfil:latência).                                 |
| `rodar-supabase.sh`     | k6 contra a homologação (`SCRIPT`, `RODADAS`).                                                    |
| `graficos.mjs`          | Gera os SVG do relatório a partir de `resultados.json`.                                           |

## Ordem

1. No SQL Editor da homologação: `10_funcoes.sql`, `20_volume.sql`, `30_medir.sql`.
2. Volume (1x = 64.544 titulares; lotes de até 10 mil, um por chamada, para não estourar o disco
   com WAL):
   ```sql
   set carga.senha = '<senha de teste>';  -- só para os testes de login
   select carga.gerar(1, 10000, 3);        -- repetir até 64544
   select carga.sessoes(1, 32272); select carga.sessoes(32273, 64544);
   select carga.gerar(64545, 66544, 3);    -- coorte do k6 (sem conta nativa)
   ```
3. Medir no banco: `select carga.medir(64544, 40);` e `select carga.medir_webhook(100);`.
4. Na VPS (k6 em container, `--cpus=2`): copiar esta pasta para `~/carga-mobimedical/mobimedical`,
   gravar `~/carga-mobimedical/.env` (modo 600) com `ANON_KEY` e `SENHA`, e rodar
   `sh rodar-bff.sh` e `SCRIPT=supabase-rpc.js sh rodar-supabase.sh`.
5. Limpar: `90_limpar.sql`.

Cuidado: o GoTrue limita logins por IP. A partir de uma só máquina, `supabase-portal.js` recebe 429
depois de ~120 logins em poucos minutos (é um dos achados do relatório).
