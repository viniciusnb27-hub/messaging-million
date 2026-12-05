---
id: EDEN-EVA-CLINIC-NATIVE-PR156-OVERRIDE-20260818
status: CANONICAL_SCOPE_OVERRIDE
owner: Eden / Terra
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
execution_branch: prep/eva-full-eden-under10-20260818
external_effects: OFF
---

# EVA — Clínica nativa dentro da Super Implementação PR #156

## Decisão de produto

Clínica é um **produto nativo da EVA**. O fornecedor white-label é apenas `ClinicProvider` e não é autoridade sobre identidade, cliente, plano, entitlement, financeiro, CRM, jornada, auditoria ou interface.

## Identidade única de cliente

Não existe uma identidade de negócio `patient` concorrente.

```text
CLIENT = pessoa atendida pelo ecossistema
PATIENT = contexto de uso clínico do mesmo CLIENT
PAYER = relação/responsabilidade financeira do CLIENT
DEPENDENT = CLIENT cujo responsável financeiro pode ser outro CLIENT
```

Todo beneficiário clínico é cliente, pague por si, dependa de outro pagante ou seja pago por empresa/terceiro.

- Supabase Auth continua autoridade única de autenticação.
- Um cliente pode ter `auth_user_id` e login próprio.
- Um cliente dependente pode existir sem login próprio.
- O titular/responsável pode operar beneficiários autorizados pelo vínculo explícito e capabilities/policy.
- Nunca criar usuário duplicado apenas para representar pagante, dependente ou paciente.
- Customer/CRM identity continua autoridade única; dados clínicos ficam segregados por domínio e não entram em scoring comercial, mídia ou Customer360 além do mínimo operacional autorizado.

## Relações de cliente

O modelo deve suportar relação explícita e versionada entre clientes, em vez de criar tipos de identidade separados. No mínimo:

- `financial_responsible`;
- `dependent`;
- `legal_guardian` quando aplicável;
- `beneficiary`;
- vínculo corporativo quando um cliente é beneficiário de contrato B2B.

A autorização para operar outro cliente deve ser derivada da relação vigente + produto + entitlement + capability + policy, nunca apenas por CPF, telefone ou parentesco textual.

## Produto e autoridade

```text
empresa -> produto Clinic -> configuração/provider/entitlements
agente EVA -> capability -> opera o produto Clinic
```

`agent_clinic_config` pode permanecer como compatibilidade temporária enquanto callers legados existirem, mas não pode continuar como autoridade final. A migração deve ser aditiva, observável e reversível; nenhum fluxo é removido antes de prova de callers e regressão.

## Provider boundary

Reutilizar os adapters existentes antes de criar código novo:

- `supabase/functions/_shared/mobmedical.ts`;
- `supabase/functions/simulator-mobmedical/index.ts`;
- `supabase/functions/simulator-clinic-create/index.ts`;
- `appointments` e `AppointmentsPage`;
- `appointment-reminders-cron` somente sob gates de efeito existentes.

O navegador nunca recebe credencial do provider e nunca chama o white-label diretamente. A EVA medeia e audita create/update client, specialties, days, times, doctors, consultation, history, magic link, payment-status reconciliation e tags conforme capacidades reais do provider.

## Portal do cliente

Criar/elevar uma única experiência clínica de cliente, preferencialmente `/cliente/saude`, mobile-first, ligada à mesma identidade Supabase e fora do backoffice interno.

A superfície deve suportar:

- seleção de beneficiário autorizado;
- plano e entitlement;
- pronto atendimento 24/7 quando elegível;
- próxima consulta;
- agendamento;
- histórico operacional de consultas;
- entrada segura na teleconsulta por link temporário/scoped;
- dados cadastrais mínimos;
- estado claro de pagamento quando aplicável.

Não expor prontuário, diagnóstico, receita, atestado ou conteúdo clínico sensível sem fonte/escopo clínico específico e autorização apropriada.

## Agenda e consistência

`appointments` deve ser reutilizado/elevado como read model EVA da agenda, com provider reference, idempotency, reconciliation e estado explícito. Antes de confirmar criação, disponibilidade precisa ser revalidada no provider. Duplicidade/retry deve retornar o mesmo efeito lógico, nunca criar consultas múltiplas silenciosamente.

Cancelamento/reagendamento só pode ser marcado como suportado quando o contrato real do provider for provado; caso contrário, exibir limitação explícita e fluxo humano/operacional, sem inventar capability.

## Financeiro

Entitlement, pagante e beneficiário são autoridades EVA. O provider recebe somente a informação necessária à consulta. Pagamento real, Pix, posting, payout e comissão continuam desligados sem GO específico. Consulta avulsa continua pré-paga; trial e benefícios seguem Offer/Product Registry.

## Segurança e privacidade

- cross-client deny, inclusive dependentes não vinculados;
- cross-company e cross-product deny;
- RLS/capability no backend, nunca só UI;
- service role nunca no browser;
- secrets apenas secret store/RPC de serviço;
- logs/traces sem CPF completo, tokens, magic links ou conteúdo clínico;
- magic link expirável, scoped, não persistido em texto aberto;
- eventos gerais recebem somente metadados operacionais clínicos minimizados;
- legal hold/retention prevalecem sobre purge;
- prompt/agent comercial não interpreta sintomas nem transforma dados clínicos em scoring.

## Política de agentes para execução

```text
LUNA = implementação, testes, QA e documentação delimitada
TERRA = coordenação, decisões, integração, segurança e aceite
SOL = DENY_BY_DEFAULT
```

Sol não é requisito de lane, review, QA, segurança, Auth, RLS, financeiro ou selo. Só pode ser escalado se Terra registrar um bloqueio P0 concreto que não conseguiu resolver, com dossier mínimo, pergunta única e reason code. Ausência de uso de Sol nunca impede PASS.

## Execução rápida

A Clínica não cria uma segunda execução. Ela entra na mesma PR #156 e no mesmo selo.

Para o delta clínico isolado, objetivo de materialização direta: `<=240s`, sem redescoberta global. O runner final unificado da PR #156 mantém seu teto próprio até medição real; a Clínica não pode acrescentar fase serial separada.

## Definition of Done clínico

- todos os pacientes/beneficiários modelados como `CLIENT`;
- nenhum `patient` como autoridade de identidade concorrente;
- pagante/dependente representados por relação explícita;
- dependente pode existir sem login próprio;
- titular só opera beneficiário autorizado;
- Clinic é Product, não propriedade de Agent;
- provider é boundary substituível;
- browser nunca recebe secret nem chama provider direto;
- adapter e agenda existentes reaproveitados;
- portal do cliente funcional;
- idempotência/reconciliation de consulta;
- dados clínicos segregados do CRM/scoring;
- negativos cross-client/company/product/capability PASS;
- PII/PHI redaction PASS;
- efeitos externos permanecem OFF;
- nenhuma autoridade paralela nova;
- nenhum backlog funcional clínico conhecido escondido em external gate.
