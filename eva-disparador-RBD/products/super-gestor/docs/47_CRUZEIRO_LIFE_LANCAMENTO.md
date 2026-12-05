# Cruzeiro Life — estado e plano de lançamento

- **Data:** 18/10/2026. **Estado das frentes atualizado em 19/10/2026** na base `e4e6b893`
  (branch `cruzeiro/integracao`, PR rascunho #483), com as 100 migrations e os testes de banco
  101 a 123.
- **Base conferida:** commit `1ebbd91f`, a cabeça do PR #478 do EVA Flow (branch
  `claude/flow-celomar-asaas`).
- **De onde vem:** o relatório de análise de 17/10 (feito sobre o commit `e4ba4ec9`), conferido
  de novo nesta base. Onde a base mudou, este documento diz o que mudou.
- **Para quem:** o dono do produto (Ederson, Yatta Tecnologia) e quem for trabalhar nas frentes.

## Resumo

- **Atualização de 19/10:** o sistema da Luto está pronto para homologar no projeto de testes.
  Estão feitas as frentes L1 a L21, L24 a L32, L34 e L35. A L22 foi feita pelo Flow e a L23 está
  coberta pelo CI verde. Só a L33 (vendas pela EVA) espera contrato. O que falta agora depende do
  dono e do cliente (seção "O que falta do dono e do cliente"). Os itens abaixo e a tabela dos 18
  bloqueios são o retrato de 18/10, mantido como histórico.
- Hoje a Cruzeiro Life funciona **só como demonstração com dados inventados**. O caminho venda →
  mensalidade → pagamento → plano ativo → telemedicina ainda não existe de verdade.
- O trabalho do Flow (PR #478) **resolveu a base**: o banco sobe do zero, as falhas graves do
  banco foram fechadas, a entrada numa empresa só acontece por convite e as telas ficaram isoladas
  por cliente. O Asaas está disponível por empresa.
- O que ainda trava o lançamento: a Luto não tem banco; a mensalidade do plano não passa pelo
  Asaas; qualquer funcionário grava quase tudo; não há venda, vendedores, contrato assinado nem
  telas de senha; e os valores do negócio dependem do cliente.
- **Nada da Cruzeiro foi apagado.** O conteúdo funerário continua aparecendo só para ela, e o de
  veículos só para quem tem `vehicle_sales` ou `vehicle_rentals`.

## Palavras técnicas usadas aqui

- **Banco:** onde os dados ficam guardados (Supabase).
- **Migration:** arquivo que cria ou muda o banco.
- **Tenant:** o cadastro de cada empresa cliente dentro do sistema.
- **Modo demonstração (mock):** o sistema mostra dados inventados e não grava nada.
- **Gateway:** a empresa que emite boleto e Pix (Asaas ou Paglog).
- **Aviso automático (webhook):** chamada que um parceiro faz ao sistema para avisar um pagamento
  ou uma mudança.
- **Proteção por empresa (RLS):** regra do banco que deixa cada empresa ver só as próprias linhas.
- **Robôs (rotinas):** programas que rodam sozinhos de tempos em tempos.
- **CI:** checagem automática do GitHub que roda os testes antes de juntar o código.

## O cliente e o produto

- **Cliente:** Luto Cruzeiro do Sul (CRUZ DO SUL LTDA-ME), plano funerário com benefícios:
  assistência funeral, translado, cremação, ossuário, sepultamento e telemedicina (MobiMedical).
  Cerca de 30 funcionários e 15 vendedores.
- **Produto:** Cruzeiro Life — Gestão de Benefícios, código `CRUZEIRO_LIFE`, tenant
  `luto-cruzeiro` (`tenants/luto-cruzeiro.json`), modelo `FUNERAL_TELEMEDICINE_V1`.
- **Código:** `products/super-gestor`, o mesmo do EVA Flow (cliente Celomar, veículos, tenant
  `celomar-patrimonio`). Toda mudança para a Luto precisa manter o Celomar funcionando.

**Regra do dono (vale para todas as frentes):** nada da Cruzeiro é apagado. O conteúdo da Cruzeiro
aparece só para ela (`commercialProductCode` `CRUZEIRO_LIFE` ou módulos `funeral_assistance` /
`telemedicine`). O conteúdo de veículos aparece só para quem tem `vehicle_sales` ou
`vehicle_rentals`. O padrão é neutro. Não usar "tem assets" nem "não tem veículo" como critério:
a Luto tem `property_leases` e, por isso, também ganha `assets` e `receivable_schedules`.

## O que o Flow resolveu no PR #478 (e a Cruzeiro aproveita)

| Item                              | O que está na base                                                                                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Linhagem das migrations 005 e 025 | A `202609200025_universal_billing_core.sql` passou a criar o cronograma universal como `billing_agreement_schedules`. A `billing_schedules` da `202609200005_operations_jobs.sql` é a mensalidade funerária e ficou igual. **Ninguém deve renomear de volta.**                                                                                                                                                          |
| Banco sobe do zero                | Em 17/10, as 77 migrations subiram sem erro num Postgres local em WASM. Ainda falta repetir num Supabase de verdade.                                                                                                                                                                                                                                                                                                    |
| Endurecimento do banco            | `202610170005_base_hardening.sql`: visitante não marca mais cobrança como paga, as tabelas filhas (como `household_members`) têm proteção por empresa, os robôs ganharam funções públicas e o cadastro de família deixou de dar erro. Completam: `202610170022_server_pending_fixes.sql` e `202610170090_pure_helpers_search_path.sql`.                                                                                 |
| Entrada na empresa (login)        | `202610170023_auth_membership_hardening.sql`: só por convite gravado pelo servidor (`public.organization_invitations`, `command_create_organization_invitation`), sem papel ADMIN por padrão. Teste de banco com 42 de 42 asserções.                                                                                                                                                                                    |
| Telas isoladas por cliente (L22)  | Perfil das telas em `apps/web/src/lib/portfolio-profile.ts`; régua de cobrança neutra fora de veículos; `/cobrancas/operacoes` só para veículos; exemplos de veículos só para veículos; `index.html` neutro; o site leva só o tenant do perfil do build (sem perfil, leva Cruzeiro e EVA Flow), sempre sem CNPJ, razão social nem administrador; teste `apps/web/tests/e2e/tenant-isolation.spec.ts` nos dois sentidos. |
| Publicação                        | O `apps/web/nginx.conf` não depende mais do servidor de demonstração (mock-api).                                                                                                                                                                                                                                                                                                                                        |
| Asaas por empresa                 | Escolha do gateway por empresa com a chave no Vault (`202610170001_payment_gateway_settings.sql`), cliente Asaas real (Pix, boleto, cancelamento), baixa automática pelo aviso do Asaas sem duplicar e segunda via refeita. Ainda não divide o pagamento nem faz cobrança recorrente.                                                                                                                                   |
| Moldes que servem para a Luto     | Juros e multa definidos no cadastro, baixa fora do sistema (`PAID_OFFLINE`), importador do Celomar (simula antes de gravar, cifra o CPF, desfaz por lote), régua de cobrança, publicação parametrizada do Celomar e CI com Deno e pgTAP (`.github/workflows/flow-super-gestor.yml`, na raiz).                                                                                                                           |

## Os 18 bloqueios do relatório, conferidos na base

"Continua" quer dizer que conferi o arquivo nesta base e o problema ainda está lá. "Resolvido"
quer dizer que a base já tem a correção. Esta tabela é o retrato da base `1ebbd91f` (18/10); as
frentes da seção seguinte trataram os bloqueios, e o estado atual está nela.

| #   | Bloqueio                               | Situação na base `1ebbd91f`                                                                                                                                                                                                                                                                                                                                                                                   | Frentes           |
| --- | -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| 1   | A Luto não tem onde rodar de verdade   | **Continua.** O banco está decidido (projeto próprio), mas não foi criado. O build padrão liga a demonstração (`apps/web/Dockerfile`, linha 8). A criação da empresa pela linha de comando chamava `provision_yatta_tenant` pela API, mas a função só existia no schema `app`; **corrigido na L14** (migration `202610190010_luto_provision_public_wrapper.sql`). Não há produção com cópia de segurança.     | L9, L14, L35      |
| 2   | Código sem a correção de banco do Flow | **Resolvido na base** (ver a tabela acima). A comparação entre o banco de testes do Flow e os arquivos está com o Flow.                                                                                                                                                                                                                                                                                       | —                 |
| 3   | Qualquer pessoa com login vira ADMIN   | **Resolvido na base** (migration `202610170023`). No projeto novo da Luto, conferir que o cadastro aberto fica desligado (no repositório, `enable_signup = false`).                                                                                                                                                                                                                                           | L34 (telas)       |
| 4   | Qualquer funcionário altera quase tudo | **Continua.** A regra geral "qualquer membro inclui e altera" (`202609190008_rls.sql`, linhas 102 a 109) vale para as tabelas com `organization_id`, inclusive a fila de integração. Comissão e cobranças já pedem permissão própria.                                                                                                                                                                         | L18, L2           |
| 5   | Regras do negócio em branco            | **Continua.** `config/luto-cruzeiro/business-rules.v1.json` e `client-intake/luto-cruzeiro-open-decisions.md` seguem pendentes.                                                                                                                                                                                                                                                                               | L4 + cliente      |
| 6   | Não existe venda nem mensalidade       | **Continua.** Nenhuma tela vende o plano, nada cria a agenda de mensalidades, a carência não é calculada e os beneficiários do plano não são criados.                                                                                                                                                                                                                                                         | L5, L15, L16, L24 |
| 7   | Cobrança do plano fora do Asaas        | **Continua.** `command_create_billing` grava `PAGLOG` fixo (`202609190009_application_commands.sql`, linha 284) em `invoices`. O Asaas só enxerga veículos e o motor universal.                                                                                                                                                                                                                               | L15, L16, L19     |
| 8   | A segunda via não encontra a família   | **Continua.** O cadastro grava o resumo do CPF sem o segredo (`202609220001_customer_360_registration_contract.sql`, linha 160).                                                                                                                                                                                                                                                                              | L17               |
| 9   | Nenhuma mensagem chega à família       | **Continua.** O Asaas está configurado para não avisar o cliente (`supabase/functions/_shared/asaas-client.ts`, linha 332); em modo de mentira a tela mostra a mensagem como entregue.                                                                                                                                                                                                                        | L12, L20          |
| 10  | O contrato nunca fica ativo            | **Continua.** A assinatura é de mentira e não há registro do termo em papel.                                                                                                                                                                                                                                                                                                                                  | L13               |
| 11  | Telemedicina só de mentira             | **Continua.** A tela compara `ATIVO` com o status do banco (`apps/web/src/pages/TelemedicinePage.tsx`, linha 8). O caminho aprovado é a EVA (ver `docs/08_MOBIMEDICAL.md`).                                                                                                                                                                                                                                   | L7, L26           |
| 12  | A carteira atual não entra             | **Continua.** O importador não grava a carteira, e o relatório local dele vai para `tools/importer/.yatta/imports`, que o git não ignora (conferido com `git check-ignore`).                                                                                                                                                                                                                                  | L10, L11, L25     |
| 13  | Ninguém consegue entrar e trabalhar    | **Parcial.** O convite existe no banco, mas não há tela de convite nem de senha, e "Salvar vendedor" fica desligado fora da demonstração (`apps/web/src/pages/TeamPage.tsx`, linha 299).                                                                                                                                                                                                                      | L34, L6           |
| 14  | Jurídico e LGPD incompletos            | **Continua.** Faltam verso do termo, regulamento, termo de telemedicina, aviso de privacidade e aprovação do advogado. O banco aceita multa de até 100% (`late_fee_basis_points` até 10000 nas migrations 0016 e 0025); a lei de consumo limita a 2%.                                                                                                                                                         | L4, L29 + cliente |
| 15  | Portas públicas abertas                | **Continua.** Os avisos da Paglog e da MobiMedical aceitam um cabeçalho fixo em modo de mentira; o `tenant-runtime` entrega a configuração inteira; a segunda via devolve o código fora de produção; o aviso do Asaas aceita o token geral; o cadastro público não confere CAPTCHA; o processamento da MobiMedical não filtra a empresa (`supabase/functions/integration-worker/index.ts`, linhas 344 a 349). | L8, L18, L21      |
| 16  | A publicação não está pronta           | **Parcial.** Resolvido: nginx sem mock-api e site sem dados da Luto nos builds de outros clientes. Continua: mapas de código públicos (`apps/web/vite.config.ts`, `sourcemap: true`), sem cabeçalhos HSTS e CSP, publicação manual e sem lugar seguro para documentos. Os subdomínios da Luto não foram conferidos de novo.                                                                                   | L9, L13, L24      |
| 17  | Telas operacionais incompletas         | **Continua.** Assistência sem comandos, portal de demonstração, Telemedicina sem status real e o link da lista de famílias para a visão 360 (abre "Cliente não encontrado"; visto na demonstração em 17/10).                                                                                                                                                                                                  | L7, L22, L27, L32 |
| 18  | Os testes não seguram a Luto           | **Parcial.** O CI do Flow roda Deno e pgTAP e o teste de isolamento das telas foi ampliado. Falta o CI verde do PR #478 e o teste de banco Luto × Celomar.                                                                                                                                                                                                                                                    | L1, L2, L23       |

## Decisões aprovadas pelo dono (17/10/2026)

1. **Banco:** a Luto terá projeto Supabase próprio, um para testes agora e outro para produção
   depois. Nesta fase nenhum banco remoto é criado ou alterado. O projeto chamado "Cruzeiro
   Life" é o desenvolvimento da EVA e **não** serve para a Luto.
2. **Gateway:** Asaas com conta própria no CNPJ da Luto. A Paglog só se o cliente exigir. Está
   registrado em `codex/DECISIONS_LOCKED.md`, item 8.
3. **Telemedicina:** a EVA fatura a Luto como empresa pós-paga, por vidas ativas, via LSX, sem
   divisão automática do pagamento no começo (detalhes em `docs/08_MOBIMEDICAL.md`).
4. **Contrato na fase 1:** registrar no sistema o termo assinado em papel (PDF + código SHA-256) e
   levar o contrato a `SIGNED`. O fornecedor de assinatura eletrônica fica para depois.
5. **Mensagens:** receptor de WhatsApp e e-mail na EVA (frente L12).
6. **Endereço de testes:** `luto-teste.yattatecnologia.com`.
7. **Segurança do dinheiro:** nunca ligar a conta Asaas de produção da MobiMedical a banco de
   testes. Atenção: o `docs/29_FLOW_AMBIENTES.md` (do Flow) ainda manda usar a chave temporária da
   MobiMedical no banco de testes do EVA Flow. Isso vale para o Celomar e **não** pode ser repetido
   na Luto.

## Valores do negócio: ainda sem resposta do cliente

Preço, adesão, manutenção, carência, cobertura, dependentes, comissão, divisão do pagamento,
atraso e cancelamento **não foram respondidos**. Nenhum valor real está no repositório, e nenhum
deve ser inventado: as frentes usam configuração marcada como pendente ou exemplo.

Sugestão para levar ao cliente, como valor configurável e não como regra: **multa por atraso até
2%** (teto da lei de consumo, CDC) e **juros de mora de 1% ao mês**.

## Frentes L1 a L35

Status em 19/10/2026, na base `e4e6b893`. A última coluna lista só o que ainda depende do dono
ou do cliente; "—" quer dizer que não falta nada do lado deles.

| Frente | Nome                                                   | Status                                                                                 | Falta do dono ou do cliente                                                                       |
| ------ | ------------------------------------------------------ | -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| L1     | Testes de guarda da Cruzeiro (telas)                   | **Feita** (testes de banco 101 a 106 e `apps/web/tests/luto-guard.test.tsx`)           | —                                                                                                 |
| L2     | Testes de isolamento entre empresas no banco           | **Feita** (bloco da L18 ligado no teste 101)                                           | —                                                                                                 |
| L3     | Documentos atualizados e plano de lançamento           | **Feita** (`docs/47` e `docs/48`, atualizados em 19/10)                                | —                                                                                                 |
| L4     | Regras de negócio da Luto versionadas                  | **Feita** (estrutura em `planRules`; valores `PENDENTE_CLIENTE`)                       | Respostas do cliente (seção "Perguntas")                                                          |
| L5     | Venda do plano, com carência e beneficiários           | **Feita** (`plan-sale`, migration `202610180010`)                                      | Preço aprovado: na produção a venda fica bloqueada enquanto ele estiver pendente                  |
| L6     | Cadastro real de vendedores                            | **Feita** (`202610180020`)                                                             | Lista de vendedores (pergunta 22)                                                                 |
| L7     | Tela de Telemedicina com dados reais                   | **Feita**                                                                              | —                                                                                                 |
| L8     | Fechar as entradas públicas                            | **Feita** (`202610180030`)                                                             | Provedor de CAPTCHA, se o cadastro público abrir (pergunta 35)                                    |
| L9     | Publicação da Luto em modo real e builds sem vazamento | **Feita**                                                                              | DNS de `luto-teste.yattatecnologia.com` apontando para a VPS (dono)                               |
| L10    | Modelos de planilha e simulação da carteira            | **Feita**                                                                              | Formato real da carteira (perguntas 24 a 26)                                                      |
| L11    | Importador sem dado pessoal aberto                     | **Feita**                                                                              | —                                                                                                 |
| L12    | Receptor de mensagens na EVA                           | **Feita** na EVA (branch `cruzeiro/eva-ponte`)                                         | Publicar o receptor na EVA (dono); número de WhatsApp e remetente de e-mail da Luto (pergunta 40) |
| L13    | Contrato assinado (termo em papel + SHA-256)           | **Feita** (`202610180040`, bucket `contract-documents`)                                | Termo e regulamento aprovados pelo advogado (pergunta 37)                                         |
| L14    | Ambiente da Luto no banco (empresa e dados de teste)   | **Feita**. A falha do `provision_yatta_tenant` pela API foi corrigida (`202610190010`) | Rodar a provisão no projeto de testes (dono)                                                      |
| L15    | Mensalidade do plano no motor universal                | **Feita** (`202610200010`)                                                             | Adesão, vencimento e preço (perguntas 1 a 4)                                                      |
| L16    | Pagamento ativa plano, carência e comissão             | **Feita** (`202610200020`)                                                             | Formas de pagamento (pergunta 12)                                                                 |
| L17    | CPF da família com segredo e cifrado                   | **Feita** (`202610190020`)                                                             | —                                                                                                 |
| L18    | Permissões por papel e fila só do servidor             | **Feita** (`202610200310`, teste 123)                                                  | O que o vendedor pode ver: hoje só a própria carteira, a confirmar (pergunta 31)                  |
| L19    | Emissão no Asaas para a família e boleto do mês        | **Feita** (`202610200210`)                                                             | Conta Asaas da Luto, sandbox e produção (pergunta 13)                                             |
| L20    | Entrega real das mensagens (super-gestor)              | **Feita** (`202610200110`)                                                             | Ligar `EVA_MESSAGES_MODE=live` com os segredos (dono; `docs/48` e `docs/49`)                      |
| L21    | Segunda via e aviso do Asaas mais firmes               | **Feita** (`202610190030`)                                                             | —                                                                                                 |
| L22    | Isolar telas por cliente                               | **Feita pelo Flow** (PR #478)                                                          | —                                                                                                 |
| L23    | Conferir os testes de navegador corrigidos pelo Flow   | **Coberta pelo CI verde**                                                              | —                                                                                                 |
| L24    | Publicação automática, agendador e alertas             | **Feita** (`202610190040`, `docs/50`)                                                  | Onde roda o agendador e canal de alerta (dono)                                                    |
| L25    | Gravação da carteira atual no banco                    | **Feita** (`202610200220`, função `luto-import`)                                       | Amostra anonimizada e data de corte (perguntas 25 e 26)                                           |
| L26    | Telemedicina pela EVA/LSX                              | **Feita** (`202610200120`)                                                             | Aceite do contrato pós-pago (pergunta 17); receptor de vidas publicado na EVA (dono)              |
| L27    | Assistência funeral (acionamento de óbito)             | **Feita** (`202610190050`)                                                             | Procedimento de óbito (pergunta 30)                                                               |
| L28    | Inadimplência e suspensão do benefício                 | **Feita** (`202610200030`)                                                             | Política de atraso (pergunta 10)                                                                  |
| L29    | Juros, multa e reajuste dos planos                     | **Feita** (`202610200040`)                                                             | Multa (até 2%), juros e reajuste (perguntas 8 e 9)                                                |
| L30    | Comissão recorrente e fechamento                       | **Feita** (`202610200230`)                                                             | Regras de comissão, inclusive a data de início `commission.effectiveFrom` (pergunta 21)           |
| L31    | Régua de cobrança para mensalidade                     | **Feita** (`202610200240`)                                                             | Dias e textos da régua (pergunta 40)                                                              |
| L32    | Portal do cliente real                                 | **Feita** (`202610190060`)                                                             | O que o cliente quer ver (pergunta 36)                                                            |
| L33    | Vendas da Luto pela EVA                                | **Pendente de contrato**                                                               | Contrato Luto × Yatta prevendo vendas pela EVA (pergunta 23)                                      |
| L34    | Contas de acesso: convite, senha e acessos da equipe   | **Feita** (`staff-invite`, `202610180050`, telas de convite e senha)                   | Lista de funções e pessoas (pergunta 32)                                                          |
| L35    | Projeto de produção da Luto                            | **Feita** (`docs/49`, `scripts/supabase-deploy.sh --profile luto`)                     | Criar o projeto de produção e as contas reais (Asaas, WhatsApp, SMTP)                             |

## O que falta do dono e do cliente

Nenhuma frente de código está aberta, fora a L33. O que falta:

**Do dono (Yatta):**

1. Cadastrar os segredos do perfil `luto` no projeto de testes (`docs/48`, seção 4.2) e rodar
   `scripts/supabase-deploy.sh flonmjawybokphaljegm --profile luto` até não sobrar `FALTA`.
2. Rodar a provisão da empresa de testes (L14) e publicar o site em
   `luto-teste.yattatecnologia.com` (L9), com o DNS apontando para a VPS.
3. Publicar na EVA os receptores de mensagens (`super-gestor-messages`) e de vidas da
   telemedicina (`super-gestor-telemedicine-lives`) e combinar os segredos das duas pontas.
4. Escolher onde roda o agendador e o canal de alerta (L24).
5. Fechar o contrato Luto × Yatta, inclusive se ele prevê vendas pela EVA (L33).
6. Na produção: criar o projeto, as contas e as chaves reais, seguindo o `docs/49` (checklist da
   seção 9).

**Do cliente (Luto Cruzeiro do Sul):** responder as perguntas da seção "Perguntas para a Cruzeiro
do Sul". As que travam o lançamento:

1. Preço, adesão, manutenção, carência, cobertura e dependentes (perguntas 1 a 7).
2. Multa (até 2%), juros, reajuste, inadimplência e cancelamento (perguntas 8 a 11).
3. Formas de pagamento e conta Asaas própria (perguntas 12 e 13).
4. Aceite da telemedicina pós-paga pela EVA (pergunta 17).
5. Comissão, com a data a partir da qual vale, e lista de vendedores (perguntas 21 e 22).
6. Amostra anonimizada da carteira e data de corte (perguntas 24 a 26).
7. Procedimento de óbito, acessos por função e o que o vendedor vê (perguntas 30 a 32).
8. Termo, regulamento, aviso de privacidade e LGPD aprovados pelo advogado (perguntas 37 a 39).
9. Número de WhatsApp, domínio, SMTP e e-mail do administrador (perguntas 40 a 43).

## Sobras vistas na demonstração (17/10)

Percorri a demonstração local da Luto (`pnpm dev:web`) com um navegador automático. Estes pontos
não fazem parte do que o Flow fechou e ficam para as frentes indicadas:

- Clicar numa família na lista de Clientes abre "Cliente não encontrado": a lista usa
  `customer-1` e a visão 360 usa `c360-1` (L22, sobra).
- O Financeiro da Luto mostra "Integração Paglog pendente" com texto fixo, mesmo com a decisão
  pelo Asaas (L22, sobra; o texto deve seguir o gateway da empresa).
- Recebíveis e Financeiro mostram exemplos de locação de imóvel ("Apartamento Centro") para a
  Luto, porque o módulo `property_leases` está ligado no cadastro dela. Não é vazamento de
  veículos; depende da pergunta 33 abaixo.
- A segunda via de demonstração da Cruzeiro ainda é escolhida pelo slug `luto-cruzeiro`, e não pelo
  produto `CRUZEIRO_LIFE` ou pelo módulo (L22, sobra).

O roteiro de demonstração (`docs/43_CRUZEIRO_LIFE_DEMO_REHEARSAL.md`) já desvia desses pontos.

## Riscos a vigiar (Cruzeiro e Celomar no mesmo código)

1. **Critério de "genérico":** não esconder conteúdo funerário por "não tem veículo" nem mostrar
   por "tem assets". Usar `CRUZEIRO_LIFE`/`funeral_assistance`/`telemedicine` para a Cruzeiro e
   `vehicle_sales`/`vehicle_rentals` para veículos.
2. **`billing_schedules`:** é a mensalidade funerária. Não renomear nem "consertar de volta" para o
   motor universal, que agora é `billing_agreement_schedules`. O
   `scripts/check-cruzeiro-life-readiness.mjs` falha se a linhagem voltar ao estado antigo.
3. **Gateway padrão:** o tenant da Luto não tem bloco `payments`, então a tela cai em Paglog. Ao
   ligar o Asaas da Luto (L14/L19), gravar o gateway de propósito, sem mudar o padrão de todo mundo.
4. **Régua de cobrança:** os passos padrão são os do Celomar. Se o robô passar a nascer para todas
   as empresas, a Luto mandaria mensagens de parcela sem ter aprovado (L31).
5. **Build:** o perfil de build `cruzeiro` também é usado pelo Docker do Celomar
   (`deploy/web-celomar.Dockerfile`, linha 18). Renomear esse perfil quebra os dois. O teste
   `apps/web/src/config/tenant.generated.test.ts` protege o tenant padrão e não pode ser afrouxado.
6. **Conta Asaas da MobiMedical:** é a conta de produção da EVA. Não ligar ao banco de testes da
   Luto (decisão 7), apesar do que diz o `docs/29_FLOW_AMBIENTES.md` para o Celomar.
7. **"Carência" tem dois sentidos:** no Flow é "dias sem multa"; na Luto é "prazo até ter direito ao
   benefício". Não misturar no mesmo campo ou rótulo.
8. **Correções em dobro:** a criação da empresa pela linha de comando (L14) e as permissões por
   papel (L18) mexem em código comum com o Celomar. Combinar com o Flow quem faz.
9. **Numeração de documentos:** este arquivo usa o número 47. A frente L9 previa
   `docs/47_LUTO_AMBIENTES.md` e a L35 usa `docs/48_LUTO_PRODUCAO.md`; a L9 deve usar outro número.

## Próximos passos

Atualizado em 19/10/2026. Os passos de 18/10 (Fase 1, CI do PR #478, venda e cobrança,
telemedicina e carteira) estão feitos no código.

1. Homologar no projeto de testes da Luto (`flonmjawybokphaljegm`): segredos, provisão da empresa,
   site em `luto-teste.yattatecnologia.com` e agendador.
2. Ligar as mensagens e a telemedicina pela EVA quando os receptores estiverem publicados.
3. Gravar as respostas do cliente em `planRules` (trocar o `PENDENTE_CLIENTE` e registrar no
   `changelog`).
4. Carteira: primeiro em simulação, depois uma amostra nos testes (L25).
5. Produção (L35) e piloto com um lote pequeno.
6. Gerar de novo os `RELEASE_READINESS_LUTO_*.json` só depois do banco certificado.

## Perguntas para a Cruzeiro do Sul

As decisões do dono já respondem parte delas do nosso lado. Onde isso acontece, a pergunta virou
uma confirmação.

### Plano e preço

1. Quem paga no plano: só o titular, também o 2º titular, ou cada dependente? O valor é por
   pessoa? O boleto é um por família ou um por pessoa?
2. Adesão: qual o valor por pessoa, em quantas parcelas e se vem junto com a 1ª mensalidade?
3. Manutenção complementar: qual a porcentagem mensal sobre a adesão? Começa junto com a adesão ou
   só depois que ela é quitada?
4. Vencimento: é um dia escolhido na venda ou um dia único para todos? Quantos dias antes o boleto
   ou o Pix deve chegar?
5. Carência: quantos dias para cada benefício (funeral, translado, cremação, ossuário,
   sepultamento, telemedicina)? Dependente incluído depois tem carência própria? Um atraso
   suspende ou zera a carência?
6. O que cada benefício do termo cobre (translado até quantos km ou quais cidades, cremação,
   ossuário, Cemitério Pedro Fuss)? Qual a área de cobertura?
7. Dependentes: quais parentescos são aceitos, há limite de idade, quantos no máximo e quanto custa
   incluir ou excluir? Todos têm CPF e data de nascimento, inclusive as crianças?
8. Reajuste anual: por qual índice (IPCA, IGP-M ou percentual fixo), em que mês e com quanto tempo
   de aviso?
9. Atraso: quanto de multa e de juros? A sugestão, dentro da lei de consumo, é multa de até 2% e
   juros de 1% ao mês. Há tolerância ou desconto por pontualidade?
10. Inadimplência: com quantos dias de atraso suspende a telemedicina, com quantos suspende a
    cobertura funeral e quando cancela? Como o cliente volta a ficar ativo? O que fazer se
    acontecer um óbito com mensalidade atrasada?
11. Cancelamento: há multa, aviso prévio ou devolução de valores?
12. Quais formas de pagamento aceitam hoje e querem manter: boleto, Pix, cartão recorrente, carnê,
    cobrador, dinheiro no balcão?
13. **Confirmação:** a proposta é receber pelo Asaas, com conta própria no CNPJ da Luto. Já têm
    conta no Asaas? A Paglog só entra se vocês fizerem questão; nesse caso, o Jean tem
    documentação oficial e ambiente de teste?
14. Precisam cobrar pelo sistema o serviço funerário particular (de quem não é associado) e taxas
    avulsas, como reativação ou segunda via de carteirinha?
15. A Luto emite nota fiscal de serviço sobre a adesão e a mensalidade? Quem é o contador?

### Telemedicina

16. A telemedicina vem em todo plano ou é vendida à parte? Qual o preço por vida para o cliente
    final? Titular e dependentes têm direito? Há limite de vidas por contrato?
17. **Confirmação:** a proposta é a Luto contratar a telemedicina da EVA como empresa pós-paga, com
    fatura mensal por vida ativa e sem divisão automática do pagamento no começo. A Luto aceita as
    condições do contrato pós-pago da EVA (no relatório de 17/10: mínimo de 5 vidas, fidelidade de
    12 meses e multa de 30% por mês não usado em caso de saída antecipada; confirmar com a EVA antes
    de enviar)?
18. Cada pessoa precisa entrar no portal da EVA com o próprio CPF para dar consentimento e liberar o
    pronto atendimento. Tudo bem? Quem dá o consentimento pelos dependentes menores? Quem na Luto
    vai incluir e tirar as vidas? Precisam de carga em lote desde o primeiro dia?
19. Quais clientes já têm telemedicina hoje, e por qual empresa ou canal?

### Divisão do pagamento e comissão

20. De cada cobrança, quanto fica com a Luto e quanto vai para a Yatta/MobiMedical (ou para outro,
    como o Cemitério Pedro Fuss)? Quem paga as tarifas de boleto e Pix?
21. Comissão: é percentual ou valor fixo? Incide sobre a adesão, sobre as mensalidades (quantas) ou
    sobre os dois? O supervisor ganha? Quando é paga? É estornada se o cliente cancelar ou atrasar?
22. Podem mandar a lista dos cerca de 15 vendedores (nome, código, equipe e supervisor), sem CPF por
    enquanto? Cada cliente antigo está ligado a um vendedor?
23. Os vendedores vão vender pelo Cruzeiro Life, pela EVA ou pelos dois? O contrato com a Yatta
    inclui vendas pela EVA?

### Carteira atual

24. Onde está a carteira hoje (qual sistema, planilha ou papel)? Quantos contratos ativos,
    suspensos e cancelados existem? Quantas vidas no total?
25. Podem mandar uma amostra pequena, com nomes e CPFs trocados, por um canal seguro (não por
    WhatsApp nem por e-mail aberto)? Conseguem entregar em CSV com ponto e vírgula ou só em Excel?
26. Qual a data de corte? Quais mensalidades trazer (só as abertas, os últimos 12 meses ou todo o
    histórico)? Há boletos já emitidos em outro sistema que não podemos cobrar de novo?
27. Os clientes antigos mantêm exatamente as condições atuais? A telemedicina será oferecida a eles
    por um aditivo?
28. Querem trazer pessoas já falecidas e atendimentos já feitos, ou só os planos ativos? Se
    trouxerem, sem a causa da morte nas anotações.
29. Os contratos em papel serão digitalizados? O nome de cada arquivo pode ser o número do
    contrato? Quem na Luto aprova cada lote de dados?

### Operação e acessos

30. Como funciona hoje o atendimento de óbito: quem a família chama, que documentos são pedidos,
    quais prestadores atendem e quem autoriza?
31. O vendedor deve ver só a própria carteira ou todos os clientes? Quem pode ver dados de
    falecimento e de telemedicina? Quem pode mudar preço, comissão e divisão? Querem verificação em
    duas etapas para administrador e financeiro?
32. Quantas pessoas da Luto vão usar o sistema e com quais funções (dono, financeiro, atendimento,
    supervisor, vendedor)? Quem aprova a entrada e a saída de cada acesso?
33. A Luto aluga imóveis? Se não, podemos desligar o módulo de Gestão de Imóveis que hoje está
    ligado no cadastro dela?
34. A Luto tem só a unidade de São José dos Pinhais ou outras unidades e pontos de venda?
35. Querem vender pela internet (autocadastro) já no início ou só pelos vendedores?
36. O que o cliente deve ver no portal: contrato, mensalidades, segunda via, dependentes,
    carteirinha, acesso à telemedicina?

### Jurídico e privacidade

37. Podem enviar o verso do termo, o regulamento e os anexos? Quem é o advogado que aprova o
    contrato novo e o aviso de privacidade?
38. **Confirmação:** no começo, vamos registrar no sistema o termo assinado em papel (PDF com código
    de integridade). Tudo bem? Para depois: aceitam um aceite eletrônico com código por mensagem, ou
    exigem um fornecedor (Clicksign, ZapSign, D4Sign)? Quem paga o custo?
39. LGPD: a Luto é a controladora e a Yatta a operadora, inclusive no acesso do suporte da Yatta? Já
    existe contrato de tratamento de dados? Por quanto tempo guardam cada tipo de dado e documento
    (termo, documentos de dependentes, certidão de óbito)? Os clientes antigos vão receber o novo
    aviso de privacidade?

### Comunicação e domínio

40. A Luto tem um número de WhatsApp próprio que pode ser ligado à EVA? Os clientes autorizaram
    receber mensagens? Em que dias e horários devem sair os lembretes? O código de acesso da
    segunda via deve chegar por WhatsApp, SMS ou e-mail?
41. Podemos deixar o próprio Asaas mandar o boleto por e-mail ou SMS enquanto o envio pela EVA não
    fica pronto, ou tudo deve sair pelo WhatsApp?
42. Quem administra o domínio da Luto na Hostinger, para criar `gestao`, `cliente` e `cadastro` sem
    mexer no site e no e-mail atuais? Os e-mails do sistema (convites, troca de senha, avisos)
    devem sair com o domínio da Luto, e quem libera a configuração SPF/DKIM?
43. Qual será o e-mail do administrador do sistema em produção? Nos testes vamos usar um e-mail de
    teste, e não o e-mail real que está hoje no cadastro.
44. Quem são os responsáveis por negócio, financeiro, dados, jurídico e operação? Qual o e-mail
    oficial de suporte (hoje é um Gmail)? Podem mandar o logo?

## Como conferir este documento

- `node scripts/check-cruzeiro-life-readiness.mjs` (em `products/super-gestor`): confere que a
  linhagem 005/025 continua corrigida nos arquivos e que o `docs/45` registra a atualização de
  18/10.
- `node scripts/static-validation.mjs`: JSON, sintaxe dos scripts e busca de segredos (o falso
  alarme com exemplos `...` foi corrigido).
- Histórico: `docs/45_CRUZEIRO_LIFE_READINESS_2026-09-22.md` e
  `docs/44_CRUZEIRO_LIFE_MOCK_TO_OPERATIONAL.md` (seções de 18/10), `DELIVERY_STATUS.md` (seção da
  Cruzeiro) e `docs/43_CRUZEIRO_LIFE_DEMO_REHEARSAL.md` (roteiro de demonstração).
