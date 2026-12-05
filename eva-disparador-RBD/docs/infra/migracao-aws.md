# Migração da EVA para a AWS — inventário, opções e plano

Data: 23/10/2026. Escopo: só análise. Nenhum recurso AWS foi criado, nada em produção foi alterado,
nenhum container foi parado. Inventário feito por SSH somente leitura (`docker ps/stats/inspect`,
configs do Traefik/Caddy, `df`, `du`).

Arquivos deste plano:

- `docs/infra/migracao-aws.md` (este documento);
- `docs/infra/eva-aws.tf` — Terraform pronto para o dono rodar com as credenciais dele;
- `docs/infra/eva-aws-cloud-init.yaml` — cloud-init idempotente usado pelo Terraform.

Decisão do dono já registrada: **o Cofre de leads (Postgres `yatta-cofre`, ~54 GB) não vai para a AWS**.

## 0. Resumo para decidir

- A VPS da Contabo fica na **França** (IP 75.119.151.19, Lauterbourg). O Supabase da EVA fica em
  **São Paulo**. Medido da VPS: ~210 ms de ida e volta até a AWS sa-east-1. Cada consulta do
  servidor (SSR, scheduler, login do paciente) paga essa viagem. Na AWS São Paulo cai para ~1–5 ms.
  Para o usuário no Brasil, a página também fica ~150–200 ms mais rápida.
- A VPS está superdimensionada: usa ~6,6 GB de 62 GB de RAM. A EVA de produção (web + scheduler +
  proxy) usa **~95 MB de RAM** e quase zero CPU. O resto é teste, legado, CI e o Cofre.
- **Recomendação: opção (d) híbrida, com a EVA numa EC2 limpa em sa-east-1 (t4g.medium)**.
  **A Contabo é mantida** (requisito do dono): fica com tudo que conecta sessão WhatsApp
  (Evolution API + db + redis), os runners de CI, o Cofre de leads, o site institucional e os
  legados até serem aposentados. Motivo: IPs de nuvem (AWS) são bloqueados com facilidade pelo
  WhatsApp. Desenho final na seção 7.
- Custo AWS estimado: **~US$ 50/mês** (on-demand). Os US$ 1.200 cobrem ~24 meses, se o crédito
  não expirar antes (ver validade em Billing → Credits; costuma ser 12 meses).
- Esforço: **~9–13 horas** no total. Janela sugerida: **domingo 01/11, 07:00–09:00 (Brasília)**.
  Não mexer antes da venda de segunda 26/10.
- Volta para a Contabo é só trocar o DNS de volta, enquanto as duas rodarem o mesmo SHA.
- Ganho para a licitação: dados processados no Brasil (LGPD), datacenter com ISO 27001/27017/27018,
  SOC 1/2/3 e PCI DSS (relatórios via AWS Artifact), SLA contratual.

Sobre "conector da AWS com o Claude": no catálogo de conectores deste app **não há conector AWS**.
A AWS publica servidores MCP próprios (open source, `awslabs/mcp`, ex.: "AWS API MCP Server"),
que rodam no PC do dono com as credenciais dele. Dá para instalar depois, mas não é preciso: o
Terraform deste PR faz tudo com 3 comandos e deixa o que foi criado revisável. Se o dono quiser que
o Claude rode os comandos, o caminho é instalar AWS CLI + Terraform no PC e criar um usuário IAM
com permissão só para este projeto (nunca a conta root).

## 1. Inventário da VPS Contabo

Máquina: `vmi3392898`, Ubuntu 24.04, 16 vCPU, 62 GB RAM, 387 GB disco (296 GB usados, 77%).
Load ~6–7 no momento da coleta (quase todo do CI: `eva-ci-dind-2-1` a 129% de CPU).
Borda: Traefik 3.6.7 do Easypanel (Docker Swarm), portas 80/443. Rotas em
`/etc/easypanel/traefik/config/*.yml|yaml` (há ~45 backups antigos misturados na pasta).

DNS (todos A → 75.119.151.19): crm, paciente, erp, core, academy, clinica, fruto, dev, eva-dev,
cruzeiro-dev, www. `cgs` e `pedidos` ainda sem registro A.

Teste HTTPS externo: crm `/readyz` 200, paciente 200, www 200, core 200, academy 307, erp 302,
**clinica 502**, **fruto 502** (rotas apontam para containers que não existem mais).

### 1.1 Produção da EVA (vai para a AWS)

| Container                                | Imagem                                         | Portas        | RAM    | Domínio          |
| ---------------------------------------- | ---------------------------------------------- | ------------- | ------ | ---------------- |
| `eva-production-bde57ac2b013`            | `eva-web:bde57ac2b013…` (244 MB)               | 3000 interno  | 52 MB  | crm, paciente    |
| `eva-scheduler-bde57ac2b013`             | mesma imagem, `node scripts/eva-scheduler.mjs` | —             | 27 MB  | —                |
| `evadisparador-production-stable`        | `caddy:2.8-alpine`                             | :3000 interno | 15 MB  | atrás do Traefik |
| `easypanel-traefik` (só as rotas da EVA) | `traefik:3.6.7`                                | 80/443        | 112 MB | crm, paciente    |

Estado em disco: `/opt/evadisparador` (6,3 GB, quase tudo worktrees de releases), com
`production/runtime.env`, `production/scheduler.env`, `stable-proxy/Caddyfile`,
`production/releases/*` (estado active/previous). Banco: Supabase gerenciado (não muda).

Dependências do runtime de produção (só nomes, sem valores):

- `SUPABASE_URL` → `cuzhggjtfamlhdvbzafj.supabase.co` (sa-east-1).
- `YATTA_PORTAL_INTERNAL_URL=http://gestorusuarios:4100` + `CENTRAL_API_KEY`: só usado em
  `createPortalSessionResponse` (`src/server.ts`), troca de token do portal legado. Sem essas
  variáveis a rota responde 503 e o login normal (Supabase direto) segue funcionando. **Na AWS,
  remover as duas variáveis** (ou manter apontando para a Contabo por HTTPS, se ainda houver uso).
- `EVA_LLM_ENDPOINT=http://10.80.0.2:11434` com `EVA_LLM_CHAT_MODE=disabled` (LLM privado já
  aposentado). Sem efeito na AWS.
- `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER=x-real-ip`: o proxy de borda **tem que** sobrescrever
  `X-Real-Ip` com o IP do cliente. Traefik faz isso; por isso o plano mantém Traefik na borda.
- `eva-redis` não aparece em nenhum env de produção → não vai.

Middlewares da borda que precisam ir junto: `eva-security-headers` (CSP, HSTS…),
`eva-request-limits` (corpo ≤ 1 MB), `eva-rate-limit` (120/min, burst 240). Já copiados no
cloud-init.

### 1.2 Fica na Contabo (por decisão ou por ainda ter uso)

| Container                                                | Função                                                   | Domínio                  | Observação                                                                                           |
| -------------------------------------------------------- | -------------------------------------------------------- | ------------------------ | ---------------------------------------------------------------------------------------------------- |
| `yatta-cofre-postgres-1` (`pgvector:pg17`)               | Cofre de leads: `mega_data` 47 GB, `agro_mailing` 6,5 GB | —                        | volume 65,7 GB. **Não migra** (decisão do dono).                                                     |
| `yatta-cofre-app-eva-unified`                            | app do Cofre / ifood leads / agro                        | core.yattatecnologia.com |                                                                                                      |
| `yatta-cofre-worker-1`                                   | worker do Cofre                                          | —                        |                                                                                                      |
| `agro-mailing-api` (`postgrest:v12.2.8`)                 | API do agro mailing                                      | via cofre                |                                                                                                      |
| `yatta-cofre-caddy-1` (alias `eva-public-caddy`)         | proxy do site e rotas legadas de www                     | www, core                |                                                                                                      |
| `yatta-site-public-improved-20261001`                    | site institucional                                       | www                      |                                                                                                      |
| `gestorusuarios`                                         | portal/SSO legado                                        | www/gestor-usuarios      | aposentar quando nenhum chamador restar                                                              |
| `yatta-academy-eva-sso-candidate`                        | Academy antiga                                           | academy (307)            | Academy agora é interna na EVA → aposentar                                                           |
| `promocao-ifood-backend/frontend`                        | promoção iFood / gestor marketplace                      | www/promocao-ifood       | dono decide                                                                                          |
| `pedido-freemobi-frontend`                               | MobiPedidos antigo                                       | www/pedido-freemobi      | some quando `pedidos.*` novo subir                                                                   |
| `disparador-freemobi_evolution-api` + db + redis (Swarm) | Evolution API (WhatsApp)                                 | painel Easypanel         | WhatsApp está desligado por flag; dono decide                                                        |
| `easypanel`, `easypanel-traefik`                         | painel + borda                                           | todos                    | painel escuta em `0.0.0.0:3000` (de fora não respondeu no teste; conferir firewall)                  |
| `eva-ci-dind-1..3`, `eva-ci-supervisor-1..3`             | runners de CI (4 vCPU/12 GB cada)                        | —                        | variável `EVA_CI_RUNNER` **não** está ligada: o CI hoje roda no GitHub. Ficam ou saem (ver opção d). |

### 1.3 Teste, candidato antigo ou lixo (pode morrer)

| Container                                                                          | Por quê                                                                                        |
| ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `eva-web-finance-cofre-v4-sso-candidate`, `eva-web-finance-v3-candidate`           | candidatos de agosto, sem rota pública                                                         |
| `eva-bridge-sso-candidate`                                                         | ponte SSO antiga; rota `crm/central-*` aponta para `disparador-central-bridge`, que não existe |
| `eva-dev-real-web` (unhealthy), `eva-dev-visual-preview-web-1`                     | previews de dev                                                                                |
| `eva-final-proxy-aa07a3f9a7a9`                                                     | proxy de validação de outubro                                                                  |
| `yatta-cofre-app-central`, `yatta-cofre-app-compact`                               | versões antigas do portal, sem rota                                                            |
| `cruzeiro-life-dev-*`, `cruzeiro-life-pilot-*`                                     | demo Cruzeiro (manter só se ainda houver demo marcada)                                         |
| `eva-flow-modular-*`, `yatta-super-gestor-pilot-mock-api-1`                        | mocks/pilotos                                                                                  |
| `yatta-dev-portal-gateway-1` (rede host)                                           | dev.yattatecnologia.com via Tailscale                                                          |
| `cgs-fila-zero`                                                                    | nginx estático; `cgs` não tem DNS                                                              |
| `fruto-app`                                                                        | rota aponta para `fruto-gateway`, que não existe (502)                                         |
| `gestor-clinica-postgres` (117 MB)                                                 | app `gestor-clinica-*` não está rodando; clinica dá 502. Fazer dump antes de remover.          |
| `eva-redis`                                                                        | sem uso em produção                                                                            |
| `supabase_*_freemobi-platform` (9 containers, ~1,2 GB RAM)                         | Supabase local de teste                                                                        |
| `supabase_*_{mobipedidos-launch,eva-revendas-local,yatta-flow-platform}` (parados) | Supabase local de teste                                                                        |
| `eva-production-*/eva-scheduler-*` parados                                         | releases antigos guardados para auditoria                                                      |

Disco: imagens 42 GB (6,7 GB recuperáveis), volumes 89 GB (Cofre 65,7 GB; CI ~18 GB; 10 bancos
Supabase de teste ~1,2 GB; um volume anônimo de 4,3 GB), `/home/ederson.junior` 58 GB (scripts,
backups e artefatos de sessões antigas), `/var/log` 2 GB. ~100 GB restantes não atribuídos sem sudo.

Riscos de segurança vistos: usuário de deploy no grupo `docker` (= root na prática); Swarm em
`*:2377/7946`; dezenas de containers antigos com segredos SSO no env; rotas Traefik para containers
inexistentes; arquivo `yatta-erp-financial-routes.yml` sem leitura para o usuário de deploy.

## 2. Opções comparadas

Preços sa-east-1, on-demand, 730 h/mês. EC2 conferido em ec2.shop (23/10/2026):
t4g.small US$ 19,56; t4g.medium US$ 39,13; t3a.medium US$ 44,17; t3.medium US$ 49,06.
Demais itens são estimativas (±15%) — confirmar no AWS Pricing Calculator antes de assinar.
Itens: EBS gp3 ~US$ 0,152/GB-mês; IPv4 público US$ 3,65/mês; snapshot ~US$ 0,07/GB-mês;
saída de dados US$ 0,15/GB após 100 GB grátis/mês.

|                           | (a) Ficar na Contabo e limpar                                  | (b) EC2 limpa "do zero"                                                  | (c) Gerenciado (Fargate + ALB)                                                                                           | (d) Híbrido: EVA na EC2, resto na Contabo |
| ------------------------- | -------------------------------------------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------- |
| Custo AWS/mês             | 0                                                              | ~US$ 50 (t4g.medium + 40 GB gp3 + IP + snapshots)                        | ~US$ 95 (Fargate web 0,5 vCPU/1 GB + scheduler 0,25/0,5 ARM ~US$ 37; ALB ~US$ 30; IPs ~US$ 11; ECR/logs/segredos ~US$ 7) | ~US$ 50                                   |
| Duração dos US$ 1.200     | —                                                              | ~24 meses (limitado pela validade do crédito)                            | ~12 meses                                                                                                                | ~24 meses                                 |
| Custo Contabo             | atual (confirmar fatura)                                       | some, se tudo sair                                                       | some, se tudo sair                                                                                                       | atual (mantida: WhatsApp, CI, Cofre)      |
| Latência até o Supabase   | ~210 ms RTT (França → SP)                                      | ~1–5 ms                                                                  | ~1–5 ms                                                                                                                  | ~1–5 ms                                   |
| SLA                       | sem SLA com crédito financeiro equivalente (conferir contrato) | 99,5% por instância (EC2 SLA)                                            | 99,99% região (ECS/Fargate e ALB multi-AZ)                                                                               | 99,5% para a EVA                          |
| Certificações (licitação) | conferir com a Contabo; dados processados na UE                | ISO 27001/27017/27018/27701, SOC 1/2/3, PCI DSS, CSA STAR; região Brasil | igual (b)                                                                                                                | igual (b) para a EVA                      |
| Backup                    | manual                                                         | snapshot diário EBS (DLM, 7 dias)                                        | sem estado no host; imagem no ECR                                                                                        | snapshot diário                           |
| Segurança                 | painel e muitos legados expostos                               | máquina só com EVA, SG 80/443/22, IMDSv2, disco cifrado                  | melhor isolamento, sem SSH                                                                                               | igual (b)                                 |
| Mudança no deploy         | nenhuma                                                        | só secrets (`VPS_HOST`, `VPS_KNOWN_HOSTS`)                               | reescrever workflow (build no GitHub, push ECR, task definitions, Secrets Manager)                                       | só secrets                                |
| Esforço                   | 3–5 h                                                          | 9–13 h                                                                   | 30–45 h                                                                                                                  | 9–13 h                                    |
| Risco                     | baixo, mas mantém latência e lixo                              | baixo (mesmo script, mesmo Traefik)                                      | médio/alto (tudo novo às vésperas de vendas)                                                                             | baixo                                     |

App Runner: não disponível em sa-east-1 (conferir no console); fora da comparação.
Lightsail (São Paulo) pode sair mais barato que (b) e usa os créditos, mas tem menos controle
(sem DLM/alarme de recuperação equivalentes); não recomendado para a licitação.

### Por que não (c) agora

A EVA roda 1 web + 1 scheduler que usam <100 MB. Pagar ALB + Fargate dobra o custo e exige
reescrever o deploy (3.500 linhas de workflow) logo no começo das vendas. Fica como passo
futuro quando houver clientes e necessidade de 99,99%.

### CI

Os runners da VPS não estão ligados (`EVA_CI_RUNNER` vazio); medido 299 s com VPS vs 367 s só
GitHub. Decisão do dono: **os runners ficam na Contabo** (ligar com
`gh variable set EVA_CI_RUNNER -b self-hosted` quando quiser). CI nunca roda na AWS.

## 3. Recomendação: (d) híbrido — EVA numa EC2 t4g.medium em sa-east-1

- **t4g.medium (2 vCPU ARM, 4 GB) + 4 GB de swap**: o release é construído no próprio host
  (`docker build` + `vite build`); 2 GB (t4g.small) é arriscado. Se o build ARM falhar por
  dependência nativa, trocar para **t3a.medium** (x86, +US$ 5/mês) mudando `instance_type` e
  `ami_ssm_parameter` para `.../amd64/...`.
- Mesmo layout da Contabo: usuário `ederson.junior`, `/opt/evadisparador`, rede Docker
  `easypanel`, Caddy `evadisparador-production-stable`, Traefik na borda com as mesmas
  middlewares. Assim `scripts/deploy-production-vps.sh` e o workflow rodam **sem mudança de
  código**; só mudam dois secrets.
- Traefik de borda (não Caddy) para manter `X-Real-Ip`, rate limit e headers idênticos.
- Sem segredos na AWS por enquanto: `runtime.env`/`scheduler.env` copiados como arquivos 600,
  igual hoje. Secrets Manager fica para a opção (c).
- Fase 2 (após 2 semanas estável): limpar o lixo da Contabo. O plano Contabo continua
  (Evolution, CI e Cofre precisam dele).

## 4. Plano passo a passo

Ordem importa. Ninguém faz deploy da EVA da T-1 até o fim do passo 9.

**Preparação (dono, ~1 h) — pode ser feita a qualquer momento**

1. Na conta AWS: ativar MFA no root, criar usuário IAM `eva-terraform` (AdministratorAccess
   temporário ou política restrita a EC2/IAM/DLM/SNS/CloudWatch/Budgets), conferir validade
   dos créditos em Billing → Credits.
2. No PC: instalar AWS CLI v2 e Terraform ≥ 1.6; `aws configure` com o usuário IAM, região `sa-east-1`.
3. Pegar a chave pública do deploy (a metade pública do secret `VPS_DEPLOY_KEY`; na Contabo:
   `cat ~/.ssh/authorized_keys` do `ederson.junior`).

**Provisionar (~1 h)**

4. ```bash
   mkdir eva-aws && cp docs/infra/eva-aws.tf docs/infra/eva-aws-cloud-init.yaml eva-aws/ && cd eva-aws
   terraform init
   terraform apply -var 'deploy_public_key=ssh-ed25519 AAAA...' -var 'alert_email=<email>'
   ```
   Confirmar o e-mail do SNS. Anotar `public_ip`.
5. No Hostinger: criar `aws-crm.yattatecnologia.com` A → `public_ip` (TTL 300). Baixar o TTL de
   `crm` e `paciente` para 300 **48 h antes da janela**.
6. `ssh ederson.junior@<public_ip> 'docker ps'` deve listar `eva-edge-traefik` e
   `evadisparador-production-stable` (cloud-init leva ~5 min).

**Bootstrap da EVA no host novo (~2–3 h)**

O script de deploy recusa host vazio ("Unable to identify a healthy EVA web container"), então o
primeiro container é criado à mão com o **mesmo SHA ativo na Contabo**.

7. Copiar segredos e código, sem passar pelo Git e sem colar em chat:
   ```bash
   # no PC do dono
   scp eva-vps:/opt/evadisparador/production/runtime.env eva-vps:/opt/evadisparador/production/scheduler.env .
   # remover YATTA_PORTAL_INTERNAL_URL, CENTRAL_API_KEY e EVA_LLM_ENDPOINT do runtime.env
   scp runtime.env scheduler.env ederson.junior@<public_ip>:/opt/evadisparador/production/
   ssh ederson.junior@<public_ip> 'chmod 600 /opt/evadisparador/production/*.env'
   # apagar as cópias locais depois
   git clone https://github.com/YattaTecnologiaTI/eva-disparador.git /tmp/eva && git -C /tmp/eva bundle create /tmp/eva.bundle main
   scp /tmp/eva.bundle ederson.junior@<public_ip>:/tmp/
   ```
8. No host novo (`SHA` = valor de `curl -sI https://crm.yattatecnologia.com/readyz | grep -i x-eva-release`):
   ```bash
   git clone /tmp/eva.bundle /opt/evadisparador/app
   git -C /opt/evadisparador/app remote set-url origin https://github.com/YattaTecnologiaTI/eva-disparador.git
   git -C /opt/evadisparador/app worktree add --detach /opt/evadisparador/releases/$SHA $SHA
   url=$(sed -n 's/^VITE_SUPABASE_URL=//p' /opt/evadisparador/production/runtime.env)
   key=$(sed -n 's/^VITE_SUPABASE_PUBLISHABLE_KEY=//p' /opt/evadisparador/production/runtime.env)
   docker build --build-arg GIT_SHA=$SHA --build-arg VITE_SUPABASE_URL=$url \
     --build-arg VITE_SUPABASE_PUBLISHABLE_KEY=$key --build-arg VITE_EVA_RELEASE_SHA=$SHA \
     --label com.yatta.eva.release=$SHA --label org.opencontainers.image.revision=$SHA \
     -t eva-web:$SHA /opt/evadisparador/releases/$SHA
   short=${SHA:0:12}
   docker run -d --name eva-production-$short --restart unless-stopped \
     --env-file /opt/evadisparador/production/runtime.env --env MCP_ENABLED=false --env EVA_LLM_CHAT_MODE=disabled \
     --network easypanel --read-only --tmpfs /tmp:rw,noexec,nosuid,size=64m --cap-drop ALL \
     --security-opt no-new-privileges:true --label com.yatta.eva.role=web --label com.yatta.eva.release=$SHA eva-web:$SHA
   # scheduler criado mas PARADO até o corte (não pode rodar junto com o da Contabo)
   docker create --name eva-scheduler-$short --restart unless-stopped \
     --env-file /opt/evadisparador/production/scheduler.env --env EVA_LLM_CHAT_MODE=disabled \
     --network easypanel --read-only --tmpfs /tmp:rw,noexec,nosuid,size=32m --cap-drop ALL \
     --security-opt no-new-privileges:true --label com.yatta.eva.role=scheduler --label com.yatta.eva.release=$SHA \
     --health-cmd 'node /app/scripts/eva-scheduler.mjs healthcheck' --health-interval 10s \
     eva-web:$SHA node /app/scripts/eva-scheduler.mjs
   printf ':3000 {\n    @documents not path /assets/*\n    header @documents Cache-Control "no-store, max-age=0"\n    reverse_proxy eva-production-%s:3000 {\n        header_up X-Forwarded-Proto https\n    }\n}\n' $short > /opt/evadisparador/stable-proxy/Caddyfile
   docker exec evadisparador-production-stable caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
   d=/opt/evadisparador/production/releases
   echo $SHA > $d/active-release; echo eva-production-$short > $d/active-container; echo eva-scheduler-$short > $d/active-scheduler
   ```
9. Teste de fumaça por `https://aws-crm.yattatecnologia.com`: `/readyz` 200 com
   `X-EVA-Release: $SHA`; login interno; tela de paciente (via `curl --resolve
paciente.yattatecnologia.com:443:<public_ip>` ou hosts local); tempo de resposta do SSR.
   Ensaio do script oficial sem tocar DNS:
   `EVA_PUBLIC_READY_URL=https://aws-crm.yattatecnologia.com/readyz` no ambiente de uma execução
   manual de `scripts/deploy-production-vps.sh $SHA_NOVO` (só se houver SHA novo em `main` já
   aprovado; senão pular).

**Corte (janela: domingo 01/11, 07:00–09:00 BRT; ~1–2 h)**

10. Congelar deploys. Conferir que Contabo e AWS servem o **mesmo SHA**.
11. Hostinger: `crm` e `paciente` A → `public_ip`. Traefik emite os certificados no primeiro
    acesso (HTTP-01; leva segundos a poucos minutos com TTL 300).
12. Quando `curl -sI https://crm.yattatecnologia.com/readyz` (de fora, ex.: celular 4G) mostrar
    o host novo: na Contabo `docker stop eva-scheduler-<short>`; na AWS
    `docker start eva-scheduler-<short>`. Nunca os dois schedulers ao mesmo tempo.
13. GitHub, environment `production`: `VPS_HOST` = `public_ip`; `VPS_KNOWN_HOSTS` = saída de
    `ssh-keyscan -t ed25519 <public_ip> | sed 's/^[^ ]*/eva-production/'`. `VPS_DEPLOY_KEY`,
    `VPS_PORT` e o usuário não mudam. Se o PR #700 (site MobiPedidos) for mesclado, ele usa os
    mesmos secrets e a pasta `/etc/easypanel/traefik/config` — já criada com esse caminho.
14. Monitorar 1 h: `/readyz`, health do scheduler, login de paciente (OTP), webhooks Asaas
    (vão para o Supabase, não mudam).
15. Deixar web e Traefik da Contabo ligados 7 dias (clientes com DNS em cache continuam
    funcionando; mesmo banco). Scheduler da Contabo fica parado.

**Volta (rollback) para a Contabo**

- Enquanto nenhum deploy novo foi feito na AWS: DNS de `crm`/`paciente` de volta para
  75.119.151.19; parar o scheduler da AWS; `docker start` do scheduler da Contabo; restaurar
  `VPS_HOST`/`VPS_KNOWN_HOSTS`. ~10 min + TTL.
- Depois de um deploy na AWS: a regra é forward-fix (nada de SHA antigo). Voltar = restaurar os
  secrets antigos e rodar o workflow com o **mesmo SHA novo** para a Contabo, depois trocar o DNS.

**Fase 2 — limpar a Contabo (~3–4 h, após 2 semanas estável)**

16. Dump de `gestor-clinica-postgres` e dos bancos Supabase de teste que alguém quiser guardar.
17. Remover os itens da seção 1.3 e os backups antigos de rota do Traefik.
18. Parar (não apagar) web/Caddy da EVA na Contabo e tirar as rotas `crm`/`paciente` do Traefik
    de lá; o scheduler da Contabo segue parado.
19. Decidir Academy antiga, gestorusuarios e promoção iFood. Evolution API e runners de CI ficam.
20. Evolution: publicar em domínio próprio com TLS e chave forte (seção 7.3) e configurar
    proxy BR por chip (seção 7.2).
21. Manter uma cópia parada da pilha EVA (imagem + envs) na Contabo como site de contingência
    (seção 7.1, item 8).

## 5. Estimativa de horas

| Etapa                               | Horas    |
| ----------------------------------- | -------- |
| Preparação conta/PC                 | 1        |
| Terraform + cloud-init              | 1        |
| Bootstrap EVA + build               | 2–3      |
| Testes de fumaça e ensaio de deploy | 1–2      |
| Corte + monitoramento               | 1–2      |
| Fase 2 (limpeza Contabo)            | 3–4      |
| **Total**                           | **9–13** |

## 6. Pendências para o dono confirmar

- Valor mensal atual da Contabo e prazo de contrato.
- Validade dos US$ 1.200 de crédito.
- Se a demo Cruzeiro, promoção iFood, Evolution API e Academy antiga ainda têm uso.
- E-mail para alertas (SNS/Budget) e para o Let's Encrypt (`acme_email`, padrão `ti@yattatecnologia.com`).
- Se o PITR (point-in-time recovery) do Supabase está contratado (plano da organização: **Pro**).
- Chips: todos os disponíveis rodam em paralelo (decisão do dono). Hoje há 9 cadastrados em `public.devices` (1 conectado, 8 desconectados em 23/10).

## 7. Desenho final de produção (híbrido AWS + Contabo)

Esta é a referência para a documentação da licitação. Execução só depois de o dono aprovar.

### 7.1 Ficha técnica

| Tema               | Desenho                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Compute         | AWS **EC2 t4g.medium** (2 vCPU Graviton/ARM, 4 GB RAM + 4 GB swap), Ubuntu 24.04 LTS, **região sa-east-1 (São Paulo)**, **1 AZ** (instância única), Elastic IP. Roda: app web/SSR da EVA (CRM, EVA Flow, portal do paciente `paciente.*`), agendador (`eva-scheduler`), Caddy interno, Traefik de borda. Contêineres `--read-only`, `--cap-drop ALL`, `no-new-privileges`.                                                                                                                                  |
| 2. Borda           | Elastic IP → **Traefik 3.6** na própria instância: TLS Let's Encrypt (renovação automática), HSTS, CSP e headers de segurança, limite de corpo 1 MB, rate limit 120 req/min por IP, `X-Real-Ip` sobrescrito com o IP real. Security Group: só 80/443 públicos e 22 (chave, sem senha, fail2ban). **Sem ALB/CloudFront/WAF/ACM na fase 1** (custo). Evolução opcional: CloudFront + AWS WAF gerenciado (~US$ 10–20/mês).                                                                                     |
| 3. Segredos        | Arquivos `runtime.env`/`scheduler.env` com permissão 600, no disco EBS **cifrado (KMS)**, fora do Git; chaves de deploy em GitHub Environment `production` (aprovação do dono). Próximo passo sugerido: SSM Parameter Store SecureString (sem custo).                                                                                                                                                                                                                                                       |
| 3. IAM             | Conta root com MFA e sem uso diário; usuário/Identity Center do dono com MFA; papel da EC2 só com `AmazonSSMManagedInstanceCore` (acesso de emergência via Session Manager, sem chaves na máquina); papel do DLM só para snapshots; IMDSv2 obrigatório; proteção contra término acidental.                                                                                                                                                                                                                  |
| 4. Observabilidade | Alarmes CloudWatch de status check com **auto-recover/reboot** + e-mail via **SNS**; **AWS Budgets** com alerta em 80% do previsto; logs Docker locais rotacionados (20 MB × 5) + access log do Traefik; endpoint `/readyz` com cabeçalho `X-EVA-Release` (SHA ativo). Uptime externo: monitor HTTP em `https://crm.yattatecnologia.com/readyz` a cada 1–5 min (UptimeRobot grátis ou Route 53 health check ~US$ 1/mês) — **a configurar**. Logs centralizados no CloudWatch Logs: opcional (~US$ 2–5/mês). |
| 5. Backups         | **Snapshot EBS diário** (Data Lifecycle Manager, 03:00 BRT, **7 dias** de retenção). Banco: **Supabase plano Pro** (backup diário gerenciado, 7 dias); **PITR: a confirmar** (add-on pago). Código: GitHub. Segredos: cópia offline do dono.                                                                                                                                                                                                                                                                |
| 6. RPO / RTO       | Servidor de app é sem estado: **RTO ~1 h** (nova instância via Terraform + bootstrap, ou restaurar snapshot); RPO de configuração 24 h. Dados: **RPO 24 h** com backup diário do Supabase, **~minutos com PITR**; RTO de restauração do banco **a confirmar** com o Supabase (tipicamente 1–2 h).                                                                                                                                                                                                           |
| 7. Imagem e deploy | Sem registry: o GitHub Actions envia um _git bundle_ com checksum por SSH; o host constrói a imagem `eva-web:<sha>` com rótulo `com.yatta.eva.release=<sha>`, sobe candidato, valida `/readyz` com o mesmo SHA, troca o Caddy e confirma pela URL pública. Só avança (forward-fix), nunca volta SHA. ECR fica como evolução se o build sair do host.                                                                                                                                                        |
| 8. DR              | Sem segunda região AWS. Contingência: (i) recriar em outra AZ de sa-east-1 a partir do snapshot (minutos); (ii) **Contabo como site de contingência**: pilha EVA parada lá, mesmo banco Supabase; troca por DNS (TTL 300 s). Opcional: cópia diária do snapshot para outra região (centavos/mês).                                                                                                                                                                                                           |
| SLA                | EC2 instância única: 99,5% (SLA de instância da AWS). Supabase Pro: sem SLA contratual (SLA existe a partir do plano Team) — **a confirmar** se a licitação exigir. Contabo: sem SLA com crédito equivalente (conferir contrato).                                                                                                                                                                                                                                                                           |
| Certificações      | AWS sa-east-1: ISO 27001, 27017, 27018, 27701, SOC 1/2/3, PCI DSS, CSA STAR (relatórios via AWS Artifact). Supabase: SOC 2 Type II (conferir relatório atual). Dados de saúde processados e armazenados no Brasil (app e banco em São Paulo).                                                                                                                                                                                                                                                               |

### 7.2 WhatsApp na Contabo e proxy brasileiro por chip

- Ficam na Contabo: stack Easypanel `disparador-freemobi_evolution-api` (Evolution API
  v2.3.7 + Postgres 17 + Redis 7) e qualquer serviço que mantenha sessão WhatsApp. uazapi é
  externa (SaaS). Hoje a Evolution é publicada em `disparador-freemobi-evolution-api.4nnhtp.easypanel.host`.
- Quem conversa com a Evolution não é o servidor da AWS: são as **Edge Functions do Supabase**
  (`device-*`, `blast-processor`, `evolution-list-instances`…), via `EVOLUTION_URL`/`EVOLUTION_API_KEY`,
  e a Evolution devolve eventos para a função `evolution-webhook`. O agendador da AWS só chama
  funções do Supabase. Logo, a mudança para a AWS não altera o caminho do WhatsApp.
- IP da Contabo também é de datacenter. Para reduzir bloqueio, **um proxy brasileiro fixo por
  chip**: a Evolution v2 aceita proxy por instância (`POST /proxy/set/{instance}`: host, porta,
  protocolo http/socks5, usuário, senha) e a uazapi também tem proxy por instância.
  Regras: IP fixo ("sticky"/ISP estático) por chip, nunca rotativo no meio da sessão; mesma
  região/DDD do número; um chip por IP; credenciais do proxy guardadas como segredo.
- Custo estimado (cotar antes): proxy ISP/residencial estático BR **~US$ 3–8 por IP/mês**;
  proxy móvel 4G BR dedicado **~US$ 40–100 por porta/mês**. Tráfego do WhatsApp sem mídia é
  baixo (~0,5–2 GB/chip/mês). Recomendação: começar com ISP estático BR; móvel só para chips
  que forem bloqueados.
- **Nada contratado (decisão do dono, 23/10).** Antes de qualquer compra: teste com 1–2 chips
  usando o período de teste de um fornecedor, proxy configurado direto na Evolution
  (`/proxy/set`), comparando 7 dias com e sem proxy (desconexões, bloqueios, entrega). Só depois
  decidir fornecedor e escala.
- Microsserviço "gateway WhatsApp" (serviço pequeno na Contabo, na frente da Evolution/uazapi,
  dono da regra chip → proxy, saúde da sessão e troca de provedor): só vale se o teste mostrar
  que a configuração por instância não basta. A EVA já abstrai o provedor nas Edge Functions
  (`provider === "evolution" | uazapi`), então o primeiro teste não precisa de serviço novo.

### 7.3 Comunicação AWS ↔ Contabo e Supabase ↔ Contabo

- AWS ↔ Contabo: hoje **não há tráfego de aplicação** entre as duas. Se surgir (ex.: app
  chamando o Cofre ou a Evolution direto), usar **Tailscale/WireGuard** (a Contabo já está numa
  rede Tailscale) ou HTTPS com **allowlist do Elastic IP da AWS** no Traefik da Contabo
  (`ipAllowList`). Nada exposto sem TLS.
- Supabase ↔ Evolution: o Supabase **não garante IP fixo de saída** das Edge Functions, então
  allowlist por IP não funciona nesse trecho. Proteção: domínio próprio com TLS (ex.:
  `wa.yattatecnologia.com` no Traefik da Contabo), `apikey` forte e rotacionada, rate limit,
  painel/manager da Evolution bloqueado para fora (allowlist do IP do escritório/Tailscale),
  e o `evolution-webhook` validando segredo compartilhado. mTLS não é suportado de forma
  confiável pelas Edge Functions; não recomendado.
- Acesso administrativo às duas máquinas: SSH só com chave; preferir Session Manager (AWS) e
  Tailscale (Contabo).

### 7.4 Custo mensal do desenho híbrido

| Item                                                          | US$/mês                                                                      |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| AWS: EC2 t4g.medium                                           | 39,13                                                                        |
| AWS: EBS gp3 40 GB                                            | ~6,10                                                                        |
| AWS: IPv4 público (Elastic IP)                                | 3,65                                                                         |
| AWS: snapshots (7 × incremental)                              | ~1–2                                                                         |
| AWS: CloudWatch alarmes, SNS, Budgets, DLM                    | ~0–1                                                                         |
| **Subtotal AWS (sai dos créditos)**                           | **~50**                                                                      |
| Contabo (mantida)                                             | valor atual da fatura (a confirmar)                                          |
| Proxies BR por chip                                           | um proxy por chip disponível; 9 chips hoje: ~27–72 (ISP) ou ~360–900 (móvel) |
| Opcionais: CloudFront + WAF / CloudWatch Logs / PITR Supabase | ~10–20 / ~2–5 / a cotar                                                      |

Com ~US$ 50/mês, os US$ 1.200 cobrem ~24 meses de AWS, limitado à validade do crédito.
