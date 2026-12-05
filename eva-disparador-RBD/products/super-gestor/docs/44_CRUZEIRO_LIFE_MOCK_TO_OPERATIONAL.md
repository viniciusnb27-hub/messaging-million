# Cruzeiro Life — decisões para sair do mock ao uso operacional

## Objetivo e fronteira

Este inventário separa o que o repositório já deixa pronto para integração do
que depende de decisão, contrato, acesso ou aprovação externa. Ele não
autoriza alterar modos, chamar providers, importar carteira, publicar uma
integração ou habilitar produção.

No estado versionado atual, o tenant `luto-cruzeiro` e a configuração do
piloto mantêm EVA, Paglog, MobiMedical, assinatura e notificações em `FAKE`.
O uso operacional real só começa após cada gate abaixo possuir um recibo
redigido e uma aprovação explícita do responsável correspondente.

## Base técnica que o Codex já deixou preparada

| Área                         | Preparação existente                                                                                                                                                                        | Limite atual                                                                                                                                                |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Núcleo Cruzeiro Life         | Customer 360, contratos, produtos, workflows, recebíveis, portal de segunda via, auditoria, inbox/outbox e contratos de tenant estão versionados.                                           | A certificação local do Supabase permanece bloqueada na migration 025; isso impede afirmar que migrations, tipos reais, pgTAP e RLS dinâmica estão prontos. |
| Paglog                       | A porta `PaymentProvider`, provider fake, idempotência de cobrança, validação de split, modelos de webhook/inbox/outbox, contrato OpenAPI de capacidades e casos de aceite estão presentes. | O OpenAPI contém placeholders e marca todas as rotas como bloqueadas até a documentação oficial. Não há adapter Paglog real.                                |
| MobiMedical                  | A porta `TelemedicineProvider`, provider fake, estados de beneficiário, webhook/inbox e contrato de elegibilidade estão presentes. O modelo exclui dados clínicos.                          | O contrato é de capacidade, não API oficial. Não há client, sandbox ou provisioning real.                                                                   |
| Assinatura                   | A porta `SignatureProvider`, provider fake, lifecycle de envelope, download de evidências e contrato OpenAPI estão presentes.                                                               | As rotas estão bloqueadas até escolha do provider e API oficial. Não há provider selecionado ou adapter real.                                               |
| Segurança e efeitos externos | Configuração de piloto em `fake`, mocks no web e mock API, validação de webhooks e bloqueio estático de produção foram auditados em `validation/external-effects-static-audit-20260922.md`. | A proteção depende de manter variáveis de Edge Functions em `fake`; modos diferentes podem alcançar adaptadores quando houver endpoint e segredo.           |
| Operação do piloto           | Há composição isolada, healthcheck e rollback documentados para uma apresentação sintética.                                                                                                 | O piloto não inclui banco persistente nem substitui backup/restauração, homologação ou publicação operacional.                                              |

## Decisões e dependências externas

| Frente                                | Decisão ou insumo externo necessário                                                                                                                                                                                                                      | O que o Codex faz depois de receber o insumo                                                                                          | Evidência exigida antes de avançar                                                                                                               |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| Responsável operacional Cruzeiro Life | Nomear responsáveis por negócio, financeiro, dados, jurídico e operação; confirmar ambiente de destino e que a carteira continua sob controle do cliente.                                                                                                 | Parametriza o tenant e os checklists sem incluir dados pessoais, credenciais ou carteira no repositório.                              | Registro de responsáveis, tenant de destino e autorização de homologação.                                                                        |
| Regras comerciais                     | Aprovar preços, adesão, parcelas, manutenção, cobertura, carência, inadimplência, cancelamento, comissão, split e responsabilidade pelas tarifas.                                                                                                         | Converte regras aprovadas em versões auditáveis, golden cases e contratos.                                                            | Aprovação comercial/financeira datada e casos de preço/split conciliados em centavos.                                                            |
| Jurídico e privacidade                | Aprovar contrato funerário, termo de telemedicina, política de privacidade, base de tratamento, retenção, DPA e textos de comunicação.                                                                                                                    | Versiona templates aprovados e restringe campos/retencão conforme a decisão.                                                          | Parecer/aprovação jurídica e de privacidade; nenhuma informação clínica fora do domínio clínico.                                                 |
| Paglog                                | Entregar OpenAPI/coleção oficial, URLs de sandbox, autenticação, credenciais segregadas, assinatura de webhook, idempotência, KYC de recebedor, Pix, boleto, split, tarifas, estorno, chargeback, liquidação, extrato, limites e processo de homologação. | Implementa o adapter oficial contra `PaymentProvider`, normalizador de status, reconciliação e testes de sandbox, sem remover o fake. | Casos de `external-specs/paglog/ACCEPTANCE_CASES.md` aprovados, inclusive timeout ambíguo, duplicidade de webhook, split, estorno e conciliação. |
| MobiMedical                           | Entregar API/sandbox, campos e formatos, autenticação, catálogo/código de produto, estados, regras de CPF/e-mail/dependentes, suspensão, reativação, cancelamento, primeiro acesso, SLA e webhooks.                                                       | Implementa client de elegibilidade/provisioning, sincronização e pendência manual, mantendo o bloqueio absoluto a dados clínicos.     | Casos de `external-specs/mobimedical/ACCEPTANCE_CASES.md` aprovados e confirmação de que nenhum dado clínico retorna ao Super Gestor.            |
| Assinatura                            | Escolher fornecedor, contratar sandbox, entregar API, autenticação, OTP aceito, webhook, prazo de URLs, cancelamento, expiração, SLA, custo e política de evidências.                                                                                     | Implementa adapter, armazenamento privado definitivo de PDF/evidências, hashes e testes de idempotência/webhook.                      | Envelope, múltiplos signatários, OTP, cancelamento, download definitivo e webhook duplicado aprovados em sandbox.                                |
| Notificações e OTP                    | Escolher canal/provider, credenciais sandbox, política de entrega, templates e consentimento para e-mail/SMS/WhatsApp.                                                                                                                                    | Implementa adapter de notificações com idempotência e recibos de entrega, preservando o modo fake até o aceite.                       | Sandbox de entrega, tratamento de falha/retry, consentimento e evidência de entrega aprovados.                                                   |
| EVA                                   | Definir contrato de API, eventos permitidos, autenticação, owner operacional e critérios de reconciliação.                                                                                                                                                | Conecta apenas os eventos comerciais aprovados pela porta de integração, sem transportar clínica ou credenciais para o navegador.     | Contrato de API aprovado e teste de integração em ambiente separado, com correlação e reconciliação.                                             |
| Carteira preexistente                 | Fornecer amostra anonimizada, responsável pelos dados, data de corte, hash de arquivo, regras de deduplicação e decisões humanas de merge/rejeição.                                                                                                       | Executa validate/dry-run e, só após certificação, a rotina transacional e idempotente com compensação.                                | Todos os gates de `docs/41_CRUZEIRO_LIFE_HOMOLOGATION_READINESS.md`, sem planilha ou dado pessoal no repositório.                                |

## Dependências técnicas ainda internas ao produto

Estas não pedem segredo de fornecedor, mas precisam ser resolvidas antes de
qualquer operação real:

1. reconciliar forward-only a história de migrations que falha por recriar o
   trigger `billing_schedules_touch_updated_at` na migration 025;
2. reiniciar a certificação local: migrations e seed do zero, tipos reais,
   pgTAP, RLS com teste positivo e negativo entre dois tenants e E2E;
3. provisionar ambiente persistente exclusivo do Cruzeiro Life, com backup
   cifrado e restauração temporária comprovada;
4. testar importação com amostra anonimizada, deduplicação contra o banco,
   aprovação humana, apply idempotente e rollback por compensação;
5. executar canário com efeitos externos ainda desligados e evidenciar health,
   observabilidade e rollback antes de qualquer alteração de modo.

## Ordem de decisão recomendada

1. Aprovar regras comerciais, jurídico/privacidade e responsáveis do cliente.
2. Resolver a certificação persistente e a segurança multi-tenant do produto.
3. Receber documentação/sandbox dos providers e implementar os adapters em
   ambientes isolados.
4. Homologar cada provider com sua matriz de aceite e reconciliação.
5. Homologar a carteira com dados anonimizados e, depois, com autorização
   específica do cliente em ambiente privado.
6. Submeter os recibos ao gate de produção. Somente então uma mudança de modo
   pode ser considerada; ela exige nova autorização e não decorre deste
   documento.

## Regras de evidência

- Credenciais, tokens, URLs privadas, CPF/CNPJ, arquivos de carteira e dados
  clínicos não entram em commits, relatórios públicos ou chat.
- Recibos guardam identificadores redigidos, SHA do release, hashes, contagens,
  resultado de teste e aprovação responsável.
- Um build verde, uma tela navegável ou um provider em estado `connecting` não
  comprovam autorização, entrega, cobrança, liquidação ou produção.

## Atualização de 2026-10-18

Base: commit `1ebbd91f` (cabeça do PR #478 do EVA Flow). As seções acima ficam
como histórico. O plano completo está em `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`.
Continua valendo a fronteira deste documento: nada aqui autoriza mudar modo,
chamar fornecedor, importar carteira ou publicar.

### O que mudou em cada área

| Área                 | Situação em 18/10                                                                                                                                                                                                                                                                                                               |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Núcleo Cruzeiro Life | A migration 025 deixou de travar o banco: o Flow renomeou o cronograma universal para `billing_agreement_schedules` e a `billing_schedules` funerária ficou igual. As 77 migrations sobem do zero num Postgres local em WASM (17/10). Falta provar num Supabase de verdade, com tipos gerados, pgTAP e RLS entre duas empresas. |
| Gateway de pagamento | **Decisão do dono:** Asaas com conta própria no CNPJ da Luto; Paglog só se o cliente exigir (`codex/DECISIONS_LOCKED.md`, item 8). Isso resolve a contradição entre o item 8 antigo ("Paglog substitui Asaas") e o código, em que o Flow já tinha colocado o Asaas como opção por empresa.                                      |
| Asaas                | **Disponível** pelo trabalho do Flow: escolha do gateway por empresa com a chave no Vault, cliente Asaas real (Pix, boleto, cancelamento), baixa automática pelo aviso do Asaas sem duplicar e segunda via refeita. Ainda não faz divisão do pagamento nem cobrança recorrente, e está configurado para não avisar o cliente.   |
| Cobrança do plano    | **Continua fora do motor universal.** A adesão e a mensalidade nascem em `invoices` pelo `command_create_billing` (`202609190009_application_commands.sql`, linha 284), com `PAGLOG` gravado fixo. O caminho do Asaas só enxerga parcelas de veículos e o motor universal. Frentes L15, L16 e L19.                              |
| Paglog               | Sem mudança: o adaptador continua bloqueado de propósito e só entra se o cliente exigir, com documentação oficial e sandbox.                                                                                                                                                                                                    |
| MobiMedical          | A MobiMedical (LSX) **já tem API usada de verdade pela EVA**, inclusive ativar e inativar paciente (`toggle-patient-status`). Caminho aprovado: a EVA fatura a Luto como empresa pós-paga, por vidas ativas, sem divisão automática no começo. O super-gestor não chama a LSX direto. Detalhes em `docs/08_MOBIMEDICAL.md`.     |
| Assinatura           | Fase 1 aprovada: registrar no sistema o termo assinado em papel (PDF + código SHA-256) e levar o contrato a `SIGNED` (frente L13). O fornecedor de assinatura eletrônica fica para depois.                                                                                                                                      |
| Notificações e OTP   | Aprovado: receptor de WhatsApp e e-mail na EVA (frente L12). Até lá nenhuma mensagem chega à família, e o código de acesso da segunda via não é entregue em produção.                                                                                                                                                           |
| EVA                  | Mesma via das notificações e da telemedicina: chamadas servidor a servidor assinadas, sem banco compartilhado.                                                                                                                                                                                                                  |
| Carteira existente   | Sem mudança: depende de banco certificado, amostra anonimizada e das frentes L10, L11 e L25.                                                                                                                                                                                                                                    |

### Dependências técnicas internas (lista acima, numerada de 1 a 5)

1. Reconciliar a migration 025: **resolvido** pelo Flow (linhagem 005/025
   corrigida, conferida pelo `scripts/check-cruzeiro-life-readiness.mjs`).
2. Certificação do zero: **parcial**. As migrations sobem num Postgres local
   em WASM; falta o Supabase de verdade, os tipos gerados, os testes de banco
   da Luto e a prova de isolamento entre duas empresas (frente L2).
3. Ambiente persistente exclusivo: **decidido, não criado**. O dono aprovou um
   projeto Supabase próprio da Luto (testes agora, produção depois). Nesta fase
   nenhum banco remoto foi criado ou alterado.
4. Importação com amostra anonimizada: **pendente** (frentes L10, L11 e L25).
5. Canário com efeitos externos desligados: **pendente** (frentes L9 e L24).
