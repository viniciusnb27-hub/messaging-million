# 8. LGPD — proteção de dados pessoais

[← Índice](README.md) · Anterior: [Segurança](07-seguranca.md) · Próximo: [Infraestrutura e operação](09-infraestrutura-e-operacao.md)

> **Resumo.** A MobiMedical trata dados pessoais comuns (nome, CPF, celular) e dados sensíveis de saúde (o fato de
> a pessoa ter plano e usar consultas). Trata só o necessário, explica isso na Política de Privacidade, registra o
> aceite de cada versão, guarda CPF, IP e códigos só como resumo criptográfico, mantém o prontuário com a plataforma
> clínica (guarda legal de 20 anos), atende pedidos do titular pelo encarregado e tem roteiro para comunicar
> incidentes à ANPD em 3 dias úteis.

Referências: Lei 13.709/2018 (LGPD); Res. CD/ANPD 15/2024; Lei 13.787/2018; Res. CFM 2.314/2022 ([cap. 2](02-requisitos-normativos.md#24-proteção-de-dados-e-segurança-da-informação)).

## 8.1 Papéis

| Papel             | Quem                                                                                                                                                                                                           | Observação                                                                                                                                                                                             |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Controlador       | **MOBIMEDICAL LTDA** (CNPJ 67.043.320/0001-08) na venda direta ao cidadão                                                                                                                                      | Na contratação pelo município, o contrato deve definir se o **município** é controlador (e a MobiMedical operadora) ou se há controladoria conjunta. Arts. 23 e 26 §1º LGPD. **A definir no contrato** |
| Encarregado (DPO) | Ederson Romualdo da Costa Junior — `juridico@mobimedical.com.br`                                                                                                                                               | Canal publicado na Política de Privacidade (art. 41)                                                                                                                                                   |
| Operadores        | AWS (infraestrutura, `sa-east-1`), Supabase (banco, autenticação, funções — AWS `sa-east-1`), Asaas (pagamentos), LSX (plataforma clínica e prontuário), provedor de conexão WhatsApp (UAZAPI) e WhatsApp/Meta | Contratos com cláusulas de proteção de dados: **a confirmar** para cada um                                                                                                                             |

## 8.2 Dados tratados, finalidade e base legal

| Categoria                 | Dados                                                                                      | Finalidade                                                 | Base legal (LGPD)                                                                                                                     | Onde fica                                           |
| ------------------------- | ------------------------------------------------------------------------------------------ | ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------- |
| Identificação             | nome, CPF, data de nascimento quando exigida pela clínica                                  | Identificar o titular, evitar fraude, cadastrar na clínica | Execução de contrato (art. 7º V); prevenção à fraude e segurança do titular (art. 11 II "g")                                          | `private` (CPF em hash nas tabelas de vínculo); LSX |
| Contato                   | celular, e-mail                                                                            | OTP, avisos de segurança, atendimento                      | Execução de contrato (art. 7º V)                                                                                                      | `private`; outbox de mensagens                      |
| Acesso                    | hash do PIN, hash de OTP, hash de IP e navegador, datas                                    | Autenticação e prevenção de fraude                         | Legítimo interesse/segurança (art. 7º IX; art. 11 II "g")                                                                             | `private.eva_patient_auth_*`                        |
| Contratuais e financeiros | plano, valores, vencimentos, status de pagamento, IDs do Asaas                             | Cobrar e manter o plano                                    | Execução de contrato (art. 7º V); obrigação legal fiscal (art. 7º II)                                                                 | `eva_finance_*`; Asaas                              |
| Saúde (sensível)          | estado do plano, vínculo com a clínica, registro de que houve sessão de PA (código e hash) | Prestar o serviço de saúde                                 | Tutela da saúde (art. 11 II "f"); execução de políticas públicas pela administração quando contratado pelo município (art. 11 II "b") | `private.eva_clinic_*`                              |
| Clínicos (sensível)       | anamnese, diagnóstico, prescrição, atestado, gravações                                     | Ato médico                                                 | Tutela da saúde (art. 11 II "f")                                                                                                      | **Somente na LSX**; a EVA não armazena              |
| Dependentes               | nome, CPF (em hash na vaga), vínculo com o titular                                         | Incluir no plano                                           | Execução de contrato; tutela da saúde                                                                                                 | `private.eva_patient_plan_slots`                    |
| Consentimento e aceite    | versão, hash do texto, data, navegador, IP em hash                                         | Provar ciência dos Termos e da Política                    | Cumprimento de obrigação legal/regulatória e exercício regular de direitos (art. 7º II e VI)                                          | `private.eva_patient_*_acceptances`                 |

Dados de saúde **não** são usados para publicidade nem compartilhados para vantagem econômica (art. 11 §4º).
Dados de cartão não passam pela EVA (vão direto ao Asaas; o portal hoje usa PIX).

## 8.3 Princípios aplicados (art. 6º)

| Princípio                    | Como se aplica                                                                                                                                                                            |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Finalidade e adequação       | Cada dado tem finalidade declarada na Política (versão 2, vigente desde 17/10/2026, `/privacidade`)                                                                                       |
| Necessidade (minimização)    | CPF de dependente, IP, OTP, PIN e identificadores guardados só em hash; nome e telefone em texto do desafio de cadastro apagados após uso (`scrubbed_at`); dados clínicos não armazenados |
| Livre acesso e transparência | Portal mostra plano, pagamentos, dependentes; Termos e Política públicos e versionados                                                                                                    |
| Segurança e prevenção        | [Capítulo 7](07-seguranca.md)                                                                                                                                                             |
| Responsabilização            | Trilhas de auditoria (`eva_commands`, `eva_event_ledger`, `privacy_audit_events`)                                                                                                         |

## 8.4 Consentimento e aceite

- Termos de Uso (versão 1, desde 16/10/2026) e Política de Privacidade (versão 2, desde 17/10/2026). Textos em
  `src/lib/patient-terms-of-use-content.ts` e `src/lib/patient-privacy-policy-content.ts`; versões registradas em
  `private.eva_patient_terms_versions` e `private.eva_patient_privacy_policy_versions` (append-only, com `content_sha256`).
- O portal **bloqueia o paciente até aceitar a versão vigente** dos dois documentos. Qualquer mudança de texto gera nova
  versão e exige novo aceite de todos.
- O TCLE do ato médico (Res. CFM 2.314, art. 15) é colhido pela plataforma clínica: **a confirmar com a LSX**.

## 8.5 Retenção

| Dado                            | Prazo                                                                        | Fundamento                   | Mecanismo                                                                                                                                                                                                      |
| ------------------------------- | ---------------------------------------------------------------------------- | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Prontuário e registros clínicos | Mínimo 20 anos                                                               | Lei 13.787/2018 art. 6º; CFM | Na LSX                                                                                                                                                                                                         |
| Dados fiscais e financeiros     | Prazos tributários (em regra 5 anos)                                         | Legislação tributária        | `eva_finance_*`                                                                                                                                                                                                |
| Aceites e trilhas de auditoria  | Enquanto necessários para comprovar cumprimento da LGPD e defesa em processo | Art. 7º VI; art. 16          | Append-only                                                                                                                                                                                                    |
| Desafios de cadastro e OTP      | Texto apagado após uso; hashes mantidos para prevenção de fraude             | Art. 16                      | `scrubbed_at`                                                                                                                                                                                                  |
| Demais dados de conta inativa   | Candidatos à retenção após 12 meses                                          | Política interna             | `private.retention_candidates` — **só lista candidatos, nunca apaga sozinho**; bloqueio legal (`privacy_legal_holds`) impede eliminação; worker desligado (`EVA_DATA_RETENTION_ENABLED=false`) até homologação |
| Registro de incidentes          | Mínimo 5 anos                                                                | Res. ANPD 15/2024            | Fora do sistema (registro do DPO)                                                                                                                                                                              |

Detalhe técnico: `docs/privacy-retention.md`.

## 8.6 Direitos do titular (art. 18)

| Direito                                     | Como é atendido                                                                                         |
| ------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| Confirmação e acesso                        | Portal mostra dados da conta, plano, pagamentos e dependentes; relatório completo pelo DPO              |
| Correção                                    | Pelo portal (dados de contato) ou pelo DPO                                                              |
| Anonimização, bloqueio ou eliminação        | Pedido ao DPO; fluxo `public.submit_privacy_request` (tipo `erasure`) com idempotência e bloqueio legal |
| Portabilidade                               | Pedido ao DPO; fluxo `submit_privacy_request` (tipo `export`)                                           |
| Informação sobre compartilhamento           | Política lista os operadores                                                                            |
| Revogação do consentimento                  | Pedido ao DPO; cancelamento do plano pelo portal                                                        |
| Cópia do prontuário (CFM 2.314 art. 3º §6º) | Solicitação encaminhada à LSX                                                                           |

Prazo de resposta adotado: **até 15 dias**. Dados com guarda legal (prontuário, fiscal) não são eliminados; o titular é
informado do motivo.

## 8.7 Transferência internacional (art. 33)

| Tratamento                                           | Local                                                                                               |
| ---------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| Banco de dados, autenticação, funções, backups       | Brasil — AWS `sa-east-1` (Supabase)                                                                 |
| Servidor de aplicação (portal e BFF)                 | Brasil — AWS `sa-east-1`                                                                            |
| Asaas, LSX                                           | Brasil (a confirmar a região de hospedagem de cada fornecedor)                                      |
| WhatsApp (Meta)                                      | Fora do Brasil — telefone e texto das mensagens (OTP, avisos, atendimento)                          |
| Atendimento automatizado no WhatsApp (modelos de IA) | Fora do Brasil — conteúdo da conversa de atendimento; não recebe dados do portal nem dados clínicos |

Os dois últimos itens devem constar da Política de Privacidade com a base do art. 33 aplicável (**a confirmar** a redação
atual sobre o atendimento automatizado).

## 8.8 Incidentes de segurança com dados pessoais

```mermaid
flowchart LR
  A[Detecção] --> B[Contenção imediata<br/>revogar chave, desativar acesso,<br/>pausar integração por flag]
  B --> C[Registro<br/>data, dados, titulares, ações]
  C --> D{Risco relevante?<br/>Res. ANPD 15/2024 art. 5º<br/>dado de saúde = sim por padrão}
  D -- sim --> E[Comunicar ANPD e titulares<br/>em até 3 dias úteis]
  D -- não --> F[Registrar justificativa]
  E --> G[Comunicar contratante<br/>conforme contrato]
  F --> G
  G --> H[Correção forward-fix<br/>e lições aprendidas]
```

- Prazos: ANPD e titulares em **3 dias úteis** do conhecimento (arts. 6º e 9º da Res. 15/2024); complementação em 20 dias úteis.
  Proposta contratual: aviso ao município em até **24 h** do conhecimento.
- Conteúdo mínimo da comunicação: art. 48 §1º LGPD (natureza dos dados, titulares, medidas técnicas, riscos, motivos de demora,
  medidas adotadas).
- Roteiro operacional detalhado: `docs/empresa/seguranca-e-lgpd.md` §9.

## 8.9 Documentos a produzir para o contrato

| Documento                                                                                    | Situação                                                           |
| -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| Relatório de Impacto à Proteção de Dados (RIPD, art. 38) para o tratamento de dados de saúde | **A elaborar** (este capítulo e os caps. 5 e 7 são a base técnica) |
| Registro das operações de tratamento (art. 37)                                               | Base: tabela 8.2; **a formalizar**                                 |
| Acordo de tratamento de dados (DPA) com o município                                          | **A elaborar** com o contrato                                      |
| DPAs com operadores (AWS, Supabase, Asaas, LSX, UAZAPI)                                      | **A confirmar**                                                    |
