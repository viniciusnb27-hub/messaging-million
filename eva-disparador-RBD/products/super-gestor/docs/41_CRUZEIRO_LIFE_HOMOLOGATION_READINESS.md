# Cruzeiro Life — prontidão para homologação com carteira preexistente

## Objetivo e limite desta fase

O **Cruzeiro Life** é o produto da Yatta para operação de planos e benefícios
funerários. Nesta fase, ele deve permitir a homologação controlada da carteira
histórica do cliente, preservando que essa carteira continua sendo dado do
cliente e não patrimônio comercial da parceria Yatta.

Este documento não autoriza produção, cobranças, comunicações, assinatura,
telemedicina, acesso à EVA ou qualquer provider externo. A integração futura
com EVA terá contrato de API próprio e não é pré-requisito para esta fase.

A homologação só começa em um ambiente persistente exclusivo do Cruzeiro Life,
separado de EVA, com `production_enabled=false` e todos os providers em `FAKE`
ou `SANDBOX`.

## Checklist de prontidão do piloto demonstrativo — 2026-09-22

Este retrato usa somente evidências versionadas no repositório. **Verde** quer
dizer que há recibo local ou configuração estática verificável; **bloqueado**
quer dizer que há falha reproduzida; **pendente** quer dizer que o gate ainda
não tem evidência de execução. Nenhum item desta seção confirma VPS, DNS, TLS,
Supabase remoto, produção, dados reais ou provider externo.

| Estado    | Gate                                     | Evidência atual e limite                                                                                                                                                                                                                                                                                                                                                 |
| --------- | ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Verde     | Aplicação local                          | `validation/desktop-full-verification-2026-09-22.json` registra `pnpm verify` aprovado: formatação, lint e typecheck nos 15 projetos, 19 testes web e build Vite. O mesmo recibo registra 12 cenários Playwright Chromium aprovados, incluindo cadastro manual, Customer 360, portal de segunda via e fluxos Cruzeiro Life. A execução foi local, sem serviços externos. |
| Verde     | Imagens isoladas FAKE                    | `validation/cruzeiro-life-local-compose-build-20260922.md` registra as imagens locais de web e mock API construídas com `.dockerignore` e variáveis FAKE de exemplo. É recibo do snapshot construído, sem containers, host remoto ou provider.                                                                                                                           |
| Verde     | Composição local isolada                 | `validation/cruzeiro-life-local-compose-certification-20260922.md` registra web e mock API `healthy`, proxy interno HTTP 200 e `/api/health` em modo fake, sem portas publicadas. A stack temporária foi removida ao final; não prova VPS, DNS, TLS ou Traefik.                                                                                                          |
| Verde     | CI de verificação                        | `validation/ci-release-static-audit-20260922.md` registra CI somente-leitura, instalação imutável pelo lockfile e E2E com mocks locais, sem deploy, secrets ou comandos remotos. É guardrail estático, não recibo de execução de workflow.                                                                                                                               |
| Verde     | Design EVA                               | `validation/design-check.json` registra snapshot exato do repositório EVA, no commit `3e76b373742fde3816659dfe7975b9a717f89dbd`, sem alterações na fonte. É prova de sincronização de design, não de mudança na produção EVA.                                                                                                                                            |
| Verde     | Limite de providers do piloto            | `deploy/.env.pilot.example` fixa `PAGLOG_MODE`, `MOBIMEDICAL_MODE`, `SIGNATURE_MODE` e `NOTIFICATION_MODE` como `fake`, além de `VITE_USE_MOCKS=true` e `PROVISION_DRY_RUN=true`. É configuração versionada; não é recibo de publicação.                                                                                                                                 |
| Verde     | Varreduras estáticas do banco            | `validation/rls-migration-static-audit-20260922.md` inventaria 55 migrations, 113 assertions pgTAP, RLS em 22 arquivos e 155 políticas. Esta leitura não executa banco nem políticas.                                                                                                                                                                                    |
| Bloqueado | Bootstrap local do Supabase              | `validation/supabase-local-certification-20260922.md` registra que a migration `202609200025_universal_billing_core.sql` tenta recriar o trigger `billing_schedules_touch_updated_at`, já criado pela migration 005 (`SQLSTATE 42710`). Por ocorrer antes das migrations 026–055, bloqueia a certificação local completa.                                                |
| Bloqueado | Tipos reais, seeds, pgTAP e RLS dinâmico | Dependem do bootstrap que falha na migration 025. As 113 assertions estão declaradas, mas não há recibo de execução contra banco local saudável. Também não há prova dinâmica de negação de `select`, `insert` e `update` entre dois tenants.                                                                                                                            |
| Pendente  | Tenant persistente e restauração         | Ainda faltam provisionamento verificável do tenant Cruzeiro Life em ambiente exclusivo, backup cifrado e restauração temporária. O roteiro está em `docs/42_CRUZEIRO_LIFE_VPS_PILOT_RUNBOOK.md`; ele não substitui recibos de execução.                                                                                                                                  |
| Pendente  | Rebuild do candidato atual               | Os recibos de imagem e compose não registram o SHA do checkout e antecedem alterações posteriores em `main`; é necessário reconstruir e repetir a certificação local para o SHA que será levado ao host.                                                                                                                                                                 |
| Pendente  | Publicação e saúde online                | Faltam evidências da stack isolada no host: health interno, homepage, rotas críticas, certificado TLS e ausência de impacto em EVA/CRM. `pnpm pilot:cruzeiro:vps:smoke` já está preparado, mas ainda não foi executado contra host autorizado.                                                                                                                           |
| Pendente  | Homologação com carteira existente       | Dependem de ambiente persistente certificado, importação transacional/deduplicação contra banco, aprovação humana, backup/restauração e amostra anonimizada. Até lá, apenas apresentação com dados artificiais é permitida.                                                                                                                                              |

Os receipts históricos de release e golden tests datados de 20/09 são úteis
como referência estática, mas não tornam os gates de runtime acima verdes para
o estado atual. A próxima certificação só pode avançar por correção
forward-only da história de migrations, sem reset de volumes nem replay de
histórico imutável.

Os recibos locais de build, compose e CI acima melhoram a prontidão do pacote,
mas permanecem vinculados ao seu escopo e instante de execução. Nenhum deles
substitui a reconstrução do SHA candidato, a verificação pós-subida do host ou
os gates de banco e dados reais.

## Situação atual do importador

O comando atual `pnpm import:validate` é adequado para a primeira triagem de
arquivos CSV: ele valida colunas, normaliza registros, calcula SHA-256 do
arquivo e encontra duplicidades **dentro do próprio arquivo** por chave externa.

Ele ainda não é uma autorização para inserir clientes reais porque:

- não consulta o banco persistente para identificar CPF, e-mail, telefone ou
  chave externa já cadastrados;
- não executa a migração transacional das linhas para pessoas, famílias,
  contratos e recebíveis;
- não registra uma decisão humana de mesclagem, atualização ou rejeição para
  possíveis coincidências;
- o relatório local pode conter dados pessoais e jamais deve ser versionado,
  enviado em chat ou usado como evidência pública.

Enquanto esses quatro pontos não forem comprovados, use exclusivamente
**VALIDATE/DRY-RUN** com amostras sintéticas ou anonimizadas. O comando
`pnpm import:apply` atual somente guarda o lote validado para processamento
posterior; ele não deve ser usado com dados reais nesta fase.

## Fronteira de dados

| Categoria                         | Permitido na homologação                                                              | Proibido nesta fase                                                     |
| --------------------------------- | ------------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Clientes e dependentes existentes | Somente no banco exclusivo do Cruzeiro Life, após aprovação do responsável do cliente | EVA, planilhas compartilhadas, repositório, ambiente de demonstração    |
| CPF/CNPJ e contatos               | Cifrados/mascarados no produto; hash para deduplicação; acesso por função             | Logs em claro, fixtures, relatórios anexados a tickets ou commits       |
| Contratos legados                 | Referência e status histórico imutáveis, com hash do documento                        | Transformar contrato legado em venda nova ou alterar condição histórica |
| Saldos preexistentes              | Registro inicial reconciliado, com origem, data de corte e aprovação                  | Cobrança automática, envio de Pix/boleto, split ou comissão             |
| Dados clínicos                    | Nenhum                                                                                | Qualquer persistência, cópia ou importação                              |

Antes do primeiro arquivo real, registrar no checklist:

1. controlador e operador de dados, finalidade e prazo de retenção;
2. organização/tenant de destino e responsáveis nomeados;
3. origem do arquivo, data de corte e SHA-256;
4. regra de exclusão, correção e atendimento ao titular;
5. confirmação de que não há dados clínicos, credenciais ou documentos fora do
   fluxo privado aprovado.

## Sequência obrigatória por lote

### 1. Preparar ambiente persistente isolado

- Criar projeto Supabase exclusivo para homologação do Cruzeiro Life.
- Aplicar migrations do zero e seeds sintéticos.
- Gerar `database.types.ts` no ambiente criado.
- Executar pgTAP, RLS e E2E contra esse ambiente.
- Provisionar somente o tenant Cruzeiro Life, com `production_enabled=false`.
- Confirmar backup cifrado e uma restauração em ambiente temporário.
- Criar usuários nominais e MFA para administrador, financeiro e operador de
  importação; não usar credencial compartilhada ou `service_role` no navegador.

**Evidência exigida:** SHA do release, lista de migrations, resultado de pgTAP,
resultado de RLS positivo e negativo, recibo de backup/restauração e smoke do
tenant. Nenhum desses recibos deve conter CPF, e-mail ou telefone.

### 2. Triar arquivo sem gravar no domínio

Receber somente CSV com cabeçalho conhecido e executar:

```bash
pnpm import:validate -- --tenant luto-cruzeiro --type customers --file /caminho/arquivo.csv
```

Para contratos e saldos, respeitar esta ordem: `customers` → `dependents` →
`legacy-contracts` → `open-balances`. Um lote com erro, cabeçalho duplicado,
linha inválida ou chave externa repetida é rejeitado e corrigido na origem.

Guardar a evidência mínima: tipo de lote, quantidade de linhas, SHA-256,
quantidade válida/inválida/repetida e identificador redigido do responsável.
Não guardar o conteúdo do arquivo nem registros normalizados como evidência.

### 3. Resolver deduplicação em três níveis

A carga real só poderá avançar quando existir relatório e decisão humana para:

1. **No arquivo:** mesma chave externa em duas linhas bloqueia o lote.
2. **No tenant Cruzeiro Life:** localizar possíveis coincidências por hash de
   CPF/CNPJ, chaves externas, e-mail normalizado e telefone normalizado.
3. **Entre tenants:** impedir toda associação, leitura ou atualização cruzada.
   A busca técnica pode verificar colisão de hash, mas o operador do Cruzeiro
   Life nunca pode ver dados de outro tenant.

Cada coincidência deve ter uma única decisão auditável: `CREATE`, `MERGE`,
`UPDATE_APPROVED` ou `REJECT`. Mesclagem só é permitida por usuário com
permissão administrativa e nunca apaga histórico, contrato ou recebível.

### 4. Dry-run transacional

Antes de escrever no domínio, a rotina definitiva deve executar em transação
reversível e devolver uma prévia com:

- registros a criar, atualizar, mesclar, rejeitar e ignorar;
- referências resolvidas e referências ausentes;
- totais de contratos, saldos e centavos; e
- plano de reversão vinculado ao `import_id`.

O dry-run não pode criar cobrança, pagamento, comissão, split, webhook,
notificação ou registro em provider. A aprovação exige dois papéis distintos:
o responsável de dados do cliente e o administrador do Cruzeiro Life.

### 5. Aplicar apenas após aprovação registrada

A futura rotina de carga deve aceitar um `import_id`, ser idempotente e gravar
todas as entidades de um lote em uma única transação por unidade coerente. Toda
linha aplicada precisa conservar `import_id`, `row_number`, chave externa e a
versão da regra utilizada. Se qualquer pré-condição falhar, a transação falha
sem carga parcial silenciosa.

Após a aplicação, fazer reconciliação por amostragem e por totais: pessoas,
dependentes, contratos, saldo em centavos, próximos vencimentos e registros
rejeitados. Para esta fase, os saldos importados ficam apenas como históricos;
nenhuma automação financeira é habilitada.

## Reversão

A reversão precisa ser planejada **antes** da aplicação e ensaiada com dados
sintéticos. Ela tem dois caminhos:

- **Lote ainda em validação/dry-run:** cancelar o `import_id`, preservar a
  auditoria e remover somente staging que não seja histórico imutável.
- **Lote já aplicado:** executar operação de compensação vinculada ao
  `import_id`; não usar exclusão física de contratos, recebíveis, auditoria ou
  eventos. A compensação restaura valores anteriores, desativa registros
  criados pelo lote quando permitido e deixa motivo, autor, data e evidência.

Nunca use restore completo como primeira opção para desfazer um lote isolado.
Backup/restauração é o último recurso para incidente amplo e deve ocorrer em
ambiente temporário antes de qualquer recuperação operacional.

## Auditoria mínima

Cada lote precisa produzir logs imutáveis e mascarados com:

- `import_id`, tenant, tipo, hash do arquivo e data de corte;
- autor, aprovador e motivo da importação;
- contagens por resultado, sem dados pessoais em claro;
- decisões de deduplicação e quem as aprovou;
- versão da rotina e SHA do release;
- início, término, erro e correlação de cada etapa;
- operação de reversão, quando houver.

Acesso a registros individuais é restrito a membro ativo do tenant e à função
apropriada. Consultas de suporte devem ser temporárias, justificadas e
auditadas. Exportações precisam registrar finalidade e não podem incluir dados
de outro tenant.

## Critérios de aceite para abrir a homologação com dados reais

Todos os itens abaixo devem estar marcados como aprovados no arquivo de
readiness e possuir evidência redigida:

- ambiente persistente exclusivo, migrations e tipos reais;
- pgTAP/RLS com testes positivos e negativos de tenant;
- backup e restauração temporária aprovados;
- tenant Cruzeiro Life provisionado, sem produção e sem providers reais;
- amostra anonimizada validada de ponta a ponta;
- deduplicação contra banco e decisão humana implementadas;
- dry-run transacional, apply idempotente e compensação por `import_id`
  implementados e ensaiados;
- auditoria mascarada e retenção aprovadas;
- reconciliação de totais e amostra aprovada pelo cliente;
- E2E do fluxo de importação aprovado;
- nenhuma cobrança, assinatura, comissão, split ou comunicação automática
  habilitada.

Se qualquer item estiver pendente, o sistema continua apto somente para
apresentação e dados artificiais.

## Evidência por lote

Use `config/cruzeiro-life/homologation-readiness.example.json` como modelo.
Copie-o para um local privado fora do repositório antes de registrar um lote
real. Não incluir planilhas, CPF/CNPJ, nomes, e-mails, telefones, documentos ou
segredos no arquivo de evidência versionado.
