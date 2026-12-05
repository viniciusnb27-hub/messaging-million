# 9. Infraestrutura e operação

[← Índice](README.md) · Anterior: [LGPD](08-lgpd.md) · Próximo: [Qualidade e testes](10-qualidade-e-testes.md)

> **Resumo.** Tudo roda na **AWS, região São Paulo (`sa-east-1`)**: a aplicação num servidor dedicado (EC2) com
> contêineres Docker, e o banco Postgres gerenciado pelo Supabase, que também opera sobre a AWS São Paulo. Cada versão
> publicada é imutável e identificada pelo código do commit; se algo dá errado, corrige-se com uma versão nova. Há
> backups automáticos diários, alarmes e um plano para voltar ao ar depois de um desastre. O capítulo também diz o que
> ainda vai ser reforçado (alta disponibilidade em duas zonas, PITR, monitor externo).

Desenho de referência da migração: `docs/infra/migracao-aws.md` (seção 7), `docs/infra/eva-aws.tf` (Terraform) e
`docs/infra/eva-aws-cloud-init.yaml` — PR yattatecnologia/eva-disparador#711. Itens **"a confirmar"** devem ser verificados
pelo avaliador no ambiente (console AWS somente leitura ou evidência exportada). **Situação em 23/10/2026:** a
migração da aplicação para este desenho foi decidida pela contratada e está planejada para antes do início do serviço; o
avaliador deve confirmar a implantação conferindo `X-EVA-Release` no host AWS e os recursos no console.

## 9.1 Visão de implantação (fase 1)

```mermaid
flowchart TB
  U([Paciente]) -->|HTTPS 443| DNS[DNS<br/>portal do paciente]
  DNS --> EIP[IP fixo — Elastic IP]
  subgraph AWS["AWS sa-east-1 (São Paulo)"]
    subgraph EC2["EC2 t4g.medium — Ubuntu 24.04 — disco EBS cifrado (KMS)"]
      TR[Traefik 3.6<br/>TLS Let's Encrypt, HSTS, CSP,<br/>limite de taxa, corpo máx. 1 MB]
      CD[Caddy interno<br/>troca de versão]
      WEB[eva-web:SHA<br/>SSR + BFF do paciente]
      SCH[eva-scheduler:SHA<br/>rotinas]
      TR --> CD --> WEB
    end
    EIP --> TR
    CW[CloudWatch<br/>alarmes de status-check<br/>com auto-recuperação] --> SNS[SNS → e-mail da operação]
    DLM[Data Lifecycle Manager<br/>snapshot EBS diário, 7 dias]
    SSM[Systems Manager<br/>acesso administrativo sem SSH aberto]
  end
  WEB & SCH -->|TLS| SB[(Supabase — Postgres 17, Auth,<br/>Edge Functions, Vault<br/>AWS sa-east-1)]
  GH[GitHub Actions<br/>ambiente protegido production] -->|SSH com chave, pacote git com checksum| EC2
```

| Camada                    | Serviço                                                                                                                                                                                                                                     | Função                           |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- |
| Rede                      | Security Group só com 80/443 públicos; 22 restrito por chave com fail2ban; IP fixo (Elastic IP)                                                                                                                                             | Superfície mínima                |
| Borda                     | Traefik 3.6 na instância: certificado Let's Encrypt, HSTS, CSP, limite de 120 req/min por IP, corpo até 1 MB, `X-Real-Ip` sobrescrito                                                                                                       | TLS e proteção de borda          |
| Aplicação                 | EC2 `t4g.medium` (2 vCPU ARM, 4 GB + 4 GB swap), Ubuntu 24.04, 1 zona de disponibilidade; contêineres `eva-web` e `eva-scheduler`                                                                                                           | SSR, BFF do paciente, rotinas    |
| Dados                     | Supabase (Postgres 17.6, Auth, Edge Functions, Vault) em `sa-east-1`, plano Pro                                                                                                                                                             | Banco, identidade, integrações   |
| Segredos                  | Arquivos de ambiente com permissão 600 em disco EBS cifrado com KMS, fora do Git; chaves de deploy no ambiente protegido `production` do GitHub; Supabase Vault e segredos das Edge Functions. Evolução: SSM Parameter Store (SecureString) | Nada em código ou imagem         |
| Identidade administrativa | Conta root com MFA e sem uso; usuário administrador com MFA; papel da instância só com SSM Core (Session Manager); IMDSv2 obrigatório; proteção contra encerramento                                                                         | Acesso humano mínimo e auditável |
| Observabilidade           | Alarmes de status-check com recuperação/reinício automático + SNS; AWS Budgets (80%); logs Docker rotacionados e log de acesso do Traefik; `/readyz` com `X-EVA-Release`                                                                    | Detecção e alerta                |
| Backup da instância       | Snapshot EBS diário (DLM, 03:00 de Brasília, retenção 7 dias)                                                                                                                                                                               | Recuperação do servidor          |

Consumo atual da aplicação em produção: cerca de 95 MB de RAM (web + agendador + proxy), muito abaixo dos 4 GB da instância.

## 9.2 Contêineres e endurecimento

- Imagem `eva-web:<SHA>` construída a partir do commit, com o SHA em _label_; a mesma imagem roda `eva-web` e `eva-scheduler`.
- Contêineres com sistema de arquivos somente leitura, sem capacidades Linux (`cap_drop: ALL`) e `no-new-privileges`
  (`docker-compose.vps.yml`).
- Verificação de saúde em `/readyz` (confere a conexão com o Supabase) antes de receber tráfego; `/releasez` e o cabeçalho
  `X-EVA-Release` informam o SHA no ar (`src/server.ts:485-493`).
- No host do paciente, rotas internas não existem (404).

## 9.3 Implantação (deploy) por SHA imutável

```mermaid
flowchart LR
  PR[PR revisado] --> CI[CI verde no PR]
  CI --> MG[Merge em main<br/>SHA de 40 caracteres]
  MG --> PV["Execução A — prévia<br/>(dry-run de migrations)"]
  PV --> AP["Execução B — aplicar<br/>migrations do escopo, Edge Functions, aplicação"]
  AP --> BND[Pacote git do SHA<br/>enviado por SSH com checksum]
  BND --> BLD[Servidor constrói eva-web:SHA]
  BLD --> HC[Novo contêiner sobe<br/>espera /readyz com o mesmo SHA]
  HC --> SW[Proxy interno troca para o novo]
  SW --> VF[Conferência pública:<br/>X-EVA-Release = SHA]
```

- Workflow: `.github/workflows/deploy-production.yml` + `scripts/deploy-production-vps.sh`, disparado manualmente por
  quem tem permissão no ambiente protegido `production` do GitHub. Entradas: `release_sha`, `edge_manifest` (escopo
  fechado de migrations e funções) e chaves separadas para prévia, aplicação de migrations, Edge Functions e aplicação.
- **Escopo fechado:** cada release declara exatamente quais migrations e Edge Functions podem sair
  (`docs/eden/specs/*.json`, verificado por `scripts/eden/check-trem-unico-release-scope.mjs`).
- **Forward-fix:** correção é sempre uma versão nova; não se volta para SHA antigo. O contêiner anterior fica parado como
  contingência de emergência.
- **Migrations** só aditivas ou compensatórias; nunca `supabase db push` direto em produção.
- **CI verde não autoriza deploy**: efeito externo exige pedido do responsável (AGENTS.md).
- Evolução prevista: registro de imagens (Amazon ECR) com imagem construída no CI.

## 9.4 Conformidade dos provedores

| Provedor          | Certificações / atestações                                                                                                                             | Disponibilidade contratual                                                      | Fonte                                                                                    |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| AWS (`sa-east-1`) | ISO/IEC 27001, 27017, 27018, 27701; SOC 1/2/3; PCI DSS Nível 1; CSA STAR (relatórios no AWS Artifact) [S]                                              | EC2: **99,5% por instância**; 99,99% por região com instâncias em 2+ zonas      | <https://aws.amazon.com/compliance/programs/>; <https://aws.amazon.com/compute/sla/> [V] |
| Supabase          | SOC 2 Tipo 2; ISO 27001; HIPAA (com BAA nos planos Team/Enterprise); AES-256 em repouso, TLS em trânsito; backup diário em planos pagos; PITR opcional | **99,9% só no plano Enterprise**; Pro e Team sem compromisso de disponibilidade | <https://supabase.com/security>; <https://supabase.com/sla> [V]                          |
| Asaas             | Instituição de pagamento autorizada pelo Banco Central; PCI DSS (**a confirmar**)                                                                      | Conforme contrato Asaas                                                         | —                                                                                        |
| LSX               | NGS2/ICP-Brasil (**a confirmar**)                                                                                                                      | Conforme contrato MobiMedical × LSX (**a confirmar**)                           | —                                                                                        |

**Consequência para o SLA.** Na fase 1 a aplicação roda numa única instância (SLA da AWS de 99,5%) e o banco está no
Supabase Pro (sem SLA). A meta de **99,5%** do [cap. 13](13-sla-proposto.md) é, portanto, compromisso operacional da
contratada, sustentado por recuperação automática da instância, snapshot diário e contingência documentada. Para
ofertar **99,9%** o desenho deve evoluir para: aplicação em 2 zonas atrás de um balanceador (ALB) ou CloudFront + WAF, e
Supabase **Enterprise** (SLA 99,9%) ou, no mínimo, **Team** (relatório SOC 2 e BAA).

## 9.5 Backup, RPO e RTO

| Ativo                                        | Mecanismo                                                             | Frequência / retenção             | RPO                          | RTO                                       |
| -------------------------------------------- | --------------------------------------------------------------------- | --------------------------------- | ---------------------------- | ----------------------------------------- |
| Banco (Supabase Pro)                         | Backup diário gerenciado                                              | Diário; 7 dias                    | ≤ 24 h                       | 1 a 2 h típico (**a confirmar** em teste) |
| Banco com PITR (compromisso para o contrato) | Point-in-Time Recovery (WAL contínuo)                                 | Janela de 7 dias ou mais          | **≤ 5 min**                  | ≤ 4 h                                     |
| Cópia lógica independente (compromisso)      | `pg_dump` cifrado em bucket S3 versionado em `sa-east-1`              | Diária; 35 dias + mensal 12 meses | ≤ 24 h                       | ≤ 8 h                                     |
| Servidor de aplicação                        | Snapshot EBS diário (DLM)                                             | 03:00 de Brasília; 7 dias         | ≤ 24 h (sem dado de negócio) | ≈ 1 h                                     |
| Aplicação                                    | Reconstruível a partir do Git + build pelo SHA + arquivos de ambiente | —                                 | 0 (sem estado)               | ≈ 1 h                                     |
| Prontuário                                   | Responsabilidade da LSX (guarda de 20 anos)                           | Contrato LSX                      | —                            | —                                         |

**Situação em 23/10/2026:** PITR **a confirmar/ligar** e restauração do banco **nunca testada**
(`docs/empresa/bancos-de-dados.md`). Para o contrato, a contratada assume: ligar PITR, implantar a cópia lógica
independente e executar **teste de restauração trimestral** com relatório ao fiscal. Até lá, o RPO efetivo é de até 24 h.

## 9.6 Observabilidade e alertas

| Sinal                   | Fonte                                                                                                       | Situação                                          |
| ----------------------- | ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------- |
| Saúde da instância      | CloudWatch status-check com recuperação/reinício automático, aviso por SNS                                  | Previsto no desenho                               |
| Custo                   | AWS Budgets (alerta em 80%)                                                                                 | Previsto no desenho                               |
| Disponibilidade externa | Monitor sintético de `/readyz` e da página de login a cada 1 min (Route 53 Health Check ou serviço externo) | **A configurar** — base da medição do SLA         |
| Erros 5xx e latência    | Log de acesso do Traefik; CloudWatch Logs (opcional)                                                        | Logs existem; alarmes a configurar                |
| Webhook Asaas           | Logs das Edge Functions (Supabase)                                                                          | Alarme para 3 respostas 5xx seguidas a configurar |
| Fila de eventos         | Idade do evento mais antigo em `eva_finance_asaas_event_inbox`                                              | Alarme > 10 min a configurar                      |
| Entrega de OTP          | `message_delivery_outbox` com falha                                                                         | Alarme > 5% em 15 min a configurar                |
| Banco                   | Painel Supabase (conexões, CPU, disco) e Advisors                                                           | Existe                                            |
| Versão no ar            | `/readyz`, `X-EVA-Release`, `verify-production-public.yml`                                                  | Existe                                            |

Alertas de aplicação são a pendência P4 do [cap. 7](07-seguranca.md#710-pendências-de-segurança-plano-de-ação) e serão
entregues antes do início do serviço.

## 9.7 Incidentes e lições

Gestão de incidente técnico (severidades e prazos no [SLA](13-sla-proposto.md)):

1. **Detectar** (alerta ou chamado) e abrir registro com horário.
2. **Conter**: desligar a integração afetada por flag; pausar workers; revogar credencial se for o caso.
3. **Comunicar** o fiscal do contrato conforme a severidade; se envolver dado pessoal, seguir o [cap. 8.8](08-lgpd.md#88-incidentes-de-segurança-com-dados-pessoais).
4. **Corrigir** por forward-fix (nova versão), com teste que reproduz a falha.
5. **Relatório pós-incidente** em até 5 dias úteis: causa, impacto, linha do tempo, ação preventiva.

Exemplo real (23/10/2026): um segredo de webhook do Asaas regravado com token maior que o limite aceito fez o webhook
responder 503 por cerca de 1 h. Correção: limite ampliado e motivo da rejeição registrado em log; lições: teste de
contrato do formato do segredo e alarme para 5xx seguidos no webhook.

## 9.8 Plano de continuidade de negócio (resumo)

| Cenário                          | Impacto                     | Resposta                                                                                                                                                                                                | Meta                                           |
| -------------------------------- | --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| Falha de hardware da instância   | Indisponibilidade curta     | Recuperação automática da EC2 (status-check)                                                                                                                                                            | Minutos                                        |
| Falha da zona de disponibilidade | Indisponibilidade do portal | Recriar a instância em outra zona a partir do snapshot EBS ou do Git + build pelo SHA; reassociar o Elastic IP                                                                                          | RTO ≈ 1 h                                      |
| Falha da região `sa-east-1`      | Indisponibilidade total     | Ambiente de contingência pré-instalado fora da AWS, com a mesma versão parada, apontando para o mesmo Supabase; troca de DNS (TTL 300 s). Se o Supabase também cair, restaurar a partir da cópia lógica | RTO ≤ 4 h (aplicação); banco conforme Supabase |
| Banco corrompido / erro humano   | Dados inconsistentes        | PITR para o instante anterior (com PITR ligado)                                                                                                                                                         | RPO ≤ 5 min; RTO ≤ 4 h                         |
| Credencial comprometida          | Risco de acesso indevido    | Rotacionar no painel do fornecedor e nos arquivos de ambiente; revogar sessões                                                                                                                          | ≤ 1 h                                          |
| Indisponibilidade da LSX         | Sem consulta por vídeo      | Aviso no portal; acionar LSX; orientar urgência para SAMU 192                                                                                                                                           | Conforme SLA LSX                               |
| Indisponibilidade do Asaas       | Sem novos PIX               | Acessos pagos continuam; cobrança emitida depois                                                                                                                                                        | —                                              |
| Bloqueio do WhatsApp             | Sem OTP                     | Login por CPF + PIN continua; troca de chip                                                                                                                                                             | ≤ 4 h                                          |
| Dependência de pessoa-chave      | Operação parada             | Segundo administrador com MFA em GitHub, Supabase e AWS; runbooks em `docs/`                                                                                                                            | Antes da assinatura                            |

Testes do plano: restauração trimestral do banco; recriação da instância a partir de snapshot semestral; simulação anual
de perda de região (_tabletop_).

## 9.9 Evolução para alta disponibilidade (fase 2, se o edital exigir)

| Item               | Fase 1 (atual)                    | Fase 2                                 |
| ------------------ | --------------------------------- | -------------------------------------- |
| Zonas da aplicação | 1                                 | 2, com balanceador (ALB) ou CloudFront |
| WAF                | Limite de taxa no Traefik         | AWS WAF com regras gerenciadas         |
| Certificado        | Let's Encrypt                     | ACM                                    |
| Imagens            | Build no servidor                 | Amazon ECR                             |
| Segredos           | Arquivo de ambiente cifrado (KMS) | SSM Parameter Store / Secrets Manager  |
| Banco              | Supabase Pro                      | Supabase Team ou Enterprise + PITR     |
| SLA ofertável      | 99,5%                             | 99,9%                                  |

## 9.10 Transição e encerramento do contrato (IN SGD 94/2022, art. 35, como referência)

- Entrega ao município, em formato aberto (CSV/JSON/SQL), dos dados do contrato: cadastros, planos, pagamentos, vínculos
  e trilhas de auditoria, em até 30 dias do pedido.
- Prontuário: cópia via LSX, conforme Res. CFM 2.314 art. 3º §§6º e 8º.
- Revogação de acessos do município e da contratada ao fim; eliminação dos dados não sujeitos a guarda legal, com termo.
- Transferência de conhecimento: esta documentação e sessão técnica com a equipe indicada.
