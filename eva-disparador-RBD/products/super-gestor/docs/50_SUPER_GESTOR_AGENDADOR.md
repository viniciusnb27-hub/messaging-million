# Super Gestor — robôs diários, agendador e alertas (frente L24)

Este guia explica como os robôs do sistema (gerar faturas, marcar atraso,
encerrar carência e os demais) passam a rodar sozinhos, como ligar o
agendador e como receber alerta quando algo parar. **Nada aqui foi ligado em
banco nenhum**: é o roteiro para quando o dono liberar.

Caminhos relativos a `products/super-gestor/`.

## 1. O que mudou

| peça                                                   | o que faz                                                                                       |
| ------------------------------------------------------ | ----------------------------------------------------------------------------------------------- |
| `supabase/migrations/202610190040_scheduler.sql`       | cria as rotinas padrão de cada empresa de planos e as funções do agendador                      |
| `supabase/functions/scheduled-jobs-worker/schedule.ts` | rotina diária roda sempre no horário local da expressão (ex.: 02:00), sem escorregar a cada dia |
| `supabase/functions/health`                            | com o segredo, também mostra a fila de falhas e as rotinas atrasadas                            |
| `scripts/super-gestor-cron.sh`                         | opção B: chama os workers pelo cron da VPS                                                      |
| `scripts/super-gestor-healthcheck.sh`                  | alerta quando o health falha, a fila de falhas cresce ou o agendador para                       |
| `.github/workflows/deploy-super-gestor.yml`            | publica migrations e funções num projeto escolhido, só à mão                                    |

## 2. Rotinas padrão por empresa

Antes, a lista de rotinas só era criada para a empresa de demonstração
`luto-cruzeiro-demo` (migration 202609200007), que nem existe num banco novo.
Agora:

- **Empresa nova**: quando a empresa é criada (`platform_tenants`) ou ganha o
  módulo `funeral_assistance` ou `telemedicine`, um gatilho cria as rotinas.
- **Empresa que já existia**: a migration roda uma vez
  `app.ensure_default_scheduled_jobs_all()`, que cria só as rotinas que faltam.
  Pode rodar de novo quando quiser (não duplica nada).
- **Quem recebe**: só empresa de planos e benefícios (módulo
  `funeral_assistance` ou `telemedicine`, modelo `FUNERAL_TELEMEDICINE_V1` ou
  produto `CRUZEIRO_LIFE`). O Celomar (veículos) não recebe nada novo: as
  rotinas dele continuam vindo do modelo de ativos.
- **Nada é sobrescrito**: rotina que já existe (desligada, ou com outro
  horário) fica como está.

Lista inteira (202609200007 mais `SUSPEND_BENEFITS`, que entrou na
202610200030, `ISSUE_PLAN_GATEWAY_CHARGES`, da 202610200210, e
`EXPIRE_STAGED_PORTFOLIO_IMPORTS`, da 202610200410; horários de São Paulo):

| rotina                            | quando        | o que faz                                                                                                          |
| --------------------------------- | ------------- | ------------------------------------------------------------------------------------------------------------------ |
| `GENERATE_INVOICES`               | 02:00         | gera as faturas do mês; nos planos, cria as mensalidades e abre as do mês (202610200010)                           |
| `MARK_OVERDUE`                    | 06:00         | marca fatura e mensalidade de plano vencidas como em atraso                                                        |
| `EMIT_DELINQUENCY_EVENTS`         | 06:15         | registra os eventos de inadimplência                                                                               |
| `END_WAITING_PERIODS`             | 06:15         | encerra a carência que chegou ao fim e abre a conferência das vidas da telemedicina                                |
| `MAKE_COMMISSIONS_ELIGIBLE`       | 06:30         | libera comissão que cumpriu a regra                                                                                |
| `SUSPEND_BENEFITS`                | 07:00         | aplica a política de atraso do planRules (pendente = não suspende; chave `auto_suspend`)                           |
| `ISSUE_PLAN_GATEWAY_CHARGES`      | 08:00         | emite no Asaas o boleto/Pix das mensalidades (só com Asaas)                                                        |
| `EXPIRE_STAGED_PORTFOLIO_IMPORTS` | 03:30         | expira o lote da carteira preparado e parado há mais de `staleDays` dias (padrão 7) e apaga só os dados de preparo |
| `RETRY_INTEGRATIONS`              | a cada 10 min | (delegada ao worker do provedor)                                                                                   |
| `MONITOR_DEAD_LETTERS`            | a cada 15 min | (delegada)                                                                                                         |
| `CHECK_PROVIDER_HEALTH`           | a cada 5 min  | (delegada)                                                                                                         |
| `RECONCILE_PAGLOG`                | 04:00         | (delegada; só com Paglog)                                                                                          |
| `DELIVER_EVA_OUTBOX`              | a cada 5 min  | (delegada; só com EVA)                                                                                             |

As regras de negócio (preço, carência, atraso, comissão) continuam vindo da
configuração; esta frente não inventa nenhum valor. Cobrança externa no Asaas
continua presa às chaves de `system_switches`, que seguem desligadas.

Para acrescentar uma rotina no futuro: nova migration que repete a lista
inteira em `app.default_scheduled_jobs()` (e, se for tipo novo, a lista inteira
de `scheduled_jobs_job_type_check`).

## 3. Agendador: duas opções (use só uma)

As rotinas só rodam quando alguém chama o `scheduled-jobs-worker`. Ele
confere `Authorization: Bearer <INTERNAL_API_HMAC_SECRET>`.

### Opção A (preferida): pg_cron + pg_net no próprio Supabase

O segredo fica no Vault e é lido a cada execução; ele **não** fica gravado no
comando do cron.

1. Painel do Supabase > Database > Extensions: ligar `pg_cron` e `pg_net`.
2. SQL Editor (como `postgres`), trocando pelo valor real **só na tela**, sem
   salvar em arquivo:

   ```sql
   select vault.create_secret('<valor do INTERNAL_API_HMAC_SECRET>', 'super_gestor_internal_api_hmac_secret');
   ```

   Se o valor mudar depois: `select vault.update_secret(id, '<novo valor>')
from vault.secrets where name = 'super_gestor_internal_api_hmac_secret';`

3. Ligar o worker das rotinas (a cada 5 minutos):

   ```sql
   select app.schedule_super_gestor_worker('https://<project-ref>.supabase.co');
   ```

   Outros workers, quando a frente pedir: `integration-worker`,
   `outbox-worker`, `notification-worker`, `workflow-worker`,
   `rental-operations`. Exemplo:
   `select app.schedule_super_gestor_worker('https://<ref>.supabase.co', 'outbox-worker');`
   Um terceiro parâmetro troca a frequência (ex.: `'*/10 * * * *'`).

4. Conferir: `select jobname, schedule, active from cron.job where jobname like 'super-gestor:%';`
   e, depois de alguns minutos, `select * from cron.job_run_details order by start_time desc limit 5;`
   e `select job_type, status, started_at from public.job_runs order by started_at desc limit 10;`.

5. Desligar: `select app.unschedule_super_gestor_worker('scheduled-jobs-worker');`

Só o dono do banco (`postgres`) consegue chamar essas funções; `service_role`,
usuários logados e visitantes não.

### Opção B: cron da VPS

Use quando não der para ligar pg_cron/pg_net no projeto.

1. Na VPS, criar `/etc/super-gestor/cron.env` (dono root, `chmod 600`):

   ```
   SUPABASE_URL=https://<project-ref>.supabase.co
   INTERNAL_API_HMAC_SECRET=<mesmo valor das Edge Functions>
   ```

2. Testar sem chamar nada: `scripts/super-gestor-cron.sh --dry-run scheduled-jobs-worker`.
3. Gerar as linhas do crontab: `scripts/super-gestor-cron.sh --print-crontab`
   (só o `scheduled-jobs-worker` vem ligado; os outros vêm comentados) e
   colar em `crontab -e`.

O script manda o segredo ao `curl` pela entrada padrão (não aparece na lista de
processos nem no log) e usa trava (`flock`) para não rodar duas chamadas do
mesmo worker ao mesmo tempo.

**Nunca ligue A e B para o mesmo worker.** Se ligar, o worker ainda evita
rodar duas vezes a mesma rotina na mesma hora (chave de idempotência), mas
fica o dobro de chamadas.

## 4. Alertas

`scripts/super-gestor-healthcheck.sh` só lê. Ele chama a função `health`
pública e a detalhada (com `HEALTH_CHECK_SECRET`) e avisa quando:

- o health não responde;
- alguma integração não está `HEALTHY`;
- a fila de falhas (dead letters abertas + rotinas com falha nas últimas 24 h
  - ações de workflow com falha) **cresceu** desde a última checagem, ou passou
    de `MAX_FAILURE_QUEUE`;
- há rotina atrasada há mais de 30 minutos (sinal de que o agendador parou);
- há rotina travada há mais de 30 minutos.

Na VPS, criar `/etc/super-gestor/healthcheck.env` (`chmod 600`):

```
SUPABASE_URL=https://<project-ref>.supabase.co
HEALTH_CHECK_SECRET=<mesmo valor da função health>
ALERT_WEBHOOK_URL=<opcional: webhook do canal de alertas>
MAX_LATE_JOBS=0
```

E no crontab: `*/10 * * * * <repo>/products/super-gestor/scripts/super-gestor-healthcheck.sh >>/var/log/super-gestor-health.log 2>&1`.
Precisa de `curl` e `jq`. O alerta sai no log (saída 1) e, se houver
`ALERT_WEBHOOK_URL`, vai em JSON `{"text": ..., "content": ...}`.

## 5. Publicação pelo GitHub (`deploy-super-gestor.yml`)

Só roda à mão (Actions > "Deploy Super Gestor (manual)" > Run workflow).

Antes do primeiro uso, o dono cria no GitHub (Settings > Environments) um
Environment por projeto, com **revisores obrigatórios**:

| Environment                  | variável `SUPABASE_PROJECT_REF` | segredos                                        |
| ---------------------------- | ------------------------------- | ----------------------------------------------- |
| `super-gestor-luto-testes`   | `flonmjawybokphaljegm`          | `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD` |
| `super-gestor-flow-testes`   | ref do EVA Flow de testes       | os mesmos                                       |
| `super-gestor-luto-producao` | ref de produção da Luto         | os mesmos                                       |
| `super-gestor-flow-producao` | ref de produção do Flow         | os mesmos                                       |

No disparo: escolher o projeto, digitar o project-ref para confirmar e deixar
"Só simular" ligado na primeira vez (mostra as migrations pendentes sem gravar
nada). O banco da EVA (raiz) é recusado. O workflow **não** liga o pg_cron nem
cadastra segredo: depois de publicar, siga a seção 3.

## 6. Ordem sugerida no banco de testes da Luto

1. Publicar (seção 5) com "Só simular"; depois de conferido, publicar de verdade.
2. Provisionar o tenant `luto-cruzeiro` (as rotinas são criadas sozinhas).
3. Conferir: `select job_type, enabled, next_run_at from public.scheduled_jobs order by job_type;`
4. Ligar o agendador (seção 3, opção A ou B).
5. Ligar o alerta (seção 4).
