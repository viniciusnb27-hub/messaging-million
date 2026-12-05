# Auditoria estática de backup, restauração e rollback — Cruzeiro Life

## Escopo e limite

Foram lidos somente os scripts e documentos versionados. Nenhum backup, dump,
restore, banco, Docker, VPS, EVA ou provider foi acessado. Portanto, este
registro valida a intenção e os guardrails dos artefatos; não é recibo de
backup nem de restauração.

## Resultado por artefato

| Artefato                                         | Evidência estática                                                                                                                                                                                     | Estado                                                       |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------ |
| `deploy/docker-compose.pilot.yml`                | O piloto contém somente `web`, `mock-api` e rede interna; não declara banco persistente próprio.                                                                                                       | Verde para a composição versionada.                          |
| `docs/42_CRUZEIRO_LIFE_VPS_PILOT_RUNBOOK.md`     | Define recuperação do piloto como snapshot de configuração, SHA, hash do compose e digests das imagens; separa explicitamente essa evidência do backup de Supabase.                                    | Verde como procedimento para dados sintéticos.               |
| `scripts/cruzeiro-life-pilot-vps-healthcheck.sh` | Faz apenas inspeções de compose, containers, HTTPS e `/api/health`; exige que os três providers declarem `fake` e não contém comandos de restart, rota, DNS, provider ou banco.                        | Verde como verificador pós-publicação somente-leitura.       |
| Rollback do piloto                               | O runbook limita o retorno a `docker compose ... down` da composição `yatta-super-gestor-pilot` e proíbe remover `easypanel`, reiniciar Traefik ou executar prune.                                     | Verde como rollback limitado da apresentação.                |
| `scripts/backup-restore-drill.sh`                | Recusa `APP_ENV=production`, requer Supabase CLI e usa `supabase db dump --local`. Produz checksum e deixa `restoreStatus` como `PENDING_TEMP_RESTORE`; não restaura nem declara êxito de restauração. | Verde como backup local condicionado; não é drill concluído. |
| `scripts/local-supabase-recovery-preflight.mjs`  | Lê somente migrations e falha quando encontra gatilhos duplicados, sem acessar Docker ou banco.                                                                                                        | Verde como preflight não destrutivo.                         |

## Bloqueios e cuidados antes de executar um drill

1. O preflight encontra `billing_schedules_touch_updated_at` nas migrations
   005 e 025. Enquanto a linhagem não for reconciliada por correção
   forward-only, não iniciar, resetar, reparar histórico nem executar o drill
   de backup/restauração.
2. Não existe `validation/backup-restore-drill.json` com restauração aprovada.
   O script só poderia marcar backup como realizado; a restauração deve ocorrer
   em instância temporária e manter `restoreStatus=PENDING_TEMP_RESTORE` até
   conferências de schema, contagens e smoke tests.
3. `validation/backups/` é excluído do pacote de release, mas não está ignorado
   no `.gitignore` atual. Como um dump pode conter dados pessoais, não executar
   esse script com carteira real até que o responsável defina armazenamento
   privado e uma proteção de versionamento apropriada. Nunca adicionar dumps
   ou seus relatórios detalhados ao Git.
4. O backup do piloto demonstrativo não prova recuperação do produto. A prova
   exigida para homologação com dados reais continua sendo backup cifrado e
   restauração temporária do ambiente persistente exclusivo do Cruzeiro Life.

## Checklist para futura execução autorizada

- [ ] decisão documentada para a reconciliação forward-only da migration 025;
- [ ] Supabase local saudável, sem dados reais, e preflight sem duplicidade;
- [ ] destino privado e política de retenção do dump aprovados antes de gerar
      qualquer artefato;
- [ ] dump local criado com checksum e identificadores redigidos;
- [ ] restauração feita somente em instância temporária isolada;
- [ ] migrations, schema, contagens, pgTAP/RLS e smoke registrados sem PII;
- [ ] `restoreStatus=PASSED` somente após a restauração, nunca por edição
      manual do JSON;
- [ ] rollback do piloto, se necessário, limitado à composição isolada e
      acompanhado de logs redigidos.
