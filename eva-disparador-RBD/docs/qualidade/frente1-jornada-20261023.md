# Frente 1 — jornada que vende (23/10/2026)

Jornada: WhatsApp inbound → SPIN → link assinado do portal → cadastro (CPF + código no WhatsApp) → PIN → plano (Familiar + adicional) → PIX (Asaas) → webhook → baixa → plano ativo → LSX → consulta.

Como foi testado:

- **Produção:** só leitura (SQL de leitura, logs, rotas públicas). Nenhuma mensagem, cobrança ou cadastro.
- **Banco:** as 668 migrations do `main` mais o seed de homologação (`scripts/homolog/`), num Postgres local (PGlite). O que é provado ali são as RPCs reais. Provedores (WhatsApp, Asaas, LSX) não foram chamados.
- **Homologação** (`tvgxoxlpdpwxbndlncdy`): parou em `20261023110800` e não tem app web (`crm-homolog`/`paciente-homolog` sem DNS). Por isso não foi alterada. Ela é compartilhada com outras frentes (a carga de escala usa 129 mil usuários lá).

## Quebras encontradas

| #   | Passo                | Quebra                                                                                                                                                                                                                                                                                                                                                                                                                                                            | Gravidade                                                                                  | Situação                                                                                                                                                                                  |
| --- | -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A   | SPIN → link          | Cliente com lead em **outra conversa ativa** (escreveu para outro chip, ou o lead ficou numa conversa antiga) não recebe o link. Recebe "O primeiro acesso ainda não está disponível". Causa: `ensure_crm_lead_for_ai` acha o lead pelo telefone e mantém o `conversation_id` antigo. `eva_patient_first_access_whatsapp_issue` só aceitava lead de conversa encerrada **e** arquivada, e devolvia `DENIED`. Em produção, 4 conversas ativas do SPIN estão assim. | P1. Vira P0 com mais de um chip e `eva.chips_conversa_cliente` desligada (hoje desligada). | **Corrigido**: migration `20261024200000` + pgTAP                                                                                                                                         |
| A2  | SPIN → link          | Só o agente de campanha era instruído a mandar o link quando a pessoa aceita a consulta grátis ou quer contratar. O SPIN (receptivo) só recebia essa instrução para "continuar o cadastro" e ouvia "não prometa link". O prompt do próprio SPIN diz o contrário ("o sistema gera um link seguro").                                                                                                                                                                | P1                                                                                         | **Corrigido** em `process-message` + teste de contrato                                                                                                                                    |
| A3  | SPIN → humano        | O prompt do SPIN, as fichas Éden (`eden/02`, `03`, `04`) e o roteador Éden (`decideSalesRoute`) mandavam para consultor toda família com mais de 3 pessoas e toda empresa. O portal já vende Familiar + 1/+2 e Empresa 1 a 4 vidas. Isso contraria a meta do dono de a EVA vender sozinha.                                                                                                                                                                        | P1                                                                                         | **Corrigido**: migration `20261024200200` (prompt do SPIN em produção), fichas regeradas e `decideSalesRoute`. Transferem só família com 6 pessoas ou mais e empresa com 5 vidas ou mais. |
| A4  | Página pública       | `/planos` (`eva_patient_public_plan_catalog`) mostrava Familiar + 1/+2 com `eva.patient_plan_family_extra` desligada; depois do login o plano some.                                                                                                                                                                                                                                                                                                               | P2                                                                                         | **Corrigido**: migration `20261024200100`                                                                                                                                                 |
| B   | Link → cadastro      | O link (`/entrada-clinica`) abre o **acesso inicial limitado**: CPF + nome + PIN. Ele termina em "Este acesso é limitado… Não há acesso a prontuário, consultas ou pagamentos" e só oferece "Ir para o Portal do paciente" (`/login`). O cliente refaz tudo no cadastro do portal para ver plano e PIX. A mensagem do WhatsApp promete "iniciar sua primeira consulta".                                                                                           | P1 (atrito; a venda ainda fecha pelo /login)                                               | Com o f2-portal: botão "Criar minha conta e escolher o plano" → `/login?cadastro=1`                                                                                                       |
| C   | PIX na homologação   | `resolveSingleProductionAsaasConnection` exigia `EVA_ASAAS_ENVIRONMENT=production`. Em sandbox, o checkout respondia 409 `patient_plan_provider_unavailable` e o worker do inbox não processava. Impedia o PIX ponta a ponta na homologação.                                                                                                                                                                                                                      | P2 (só homologação)                                                                        | **Corrigido**: conexão única do ambiente configurado                                                                                                                                      |
| D   | Plano Familiar + 1/2 | A Edge `eva-patient-plan-checkout` do `main` só aceita `INDIVIDUAL…COMPANY_4` e até 3 dependentes. `FAMILY_PLUS_1/2` (já à venda no portal desde 22:07) dá 400.                                                                                                                                                                                                                                                                                                   | **P0**                                                                                     | Já corrigido pelo f3-financeiro (commit `9abc4041`), não no main                                                                                                                          |
| E   | PIX em produção      | `asaas_patient_subscription_ambiguous_customer` às 22:28 e 22:37 (teste do dono).                                                                                                                                                                                                                                                                                                                                                                                 | P0                                                                                         | Sessão hotfix-pix                                                                                                                                                                         |
| F   | Inbound de campanha  | "Oi" de número que já recebeu campanha vai para o Agente 1 parado.                                                                                                                                                                                                                                                                                                                                                                                                | P0                                                                                         | Sessão hotfix-inbound (`20261024260000`)                                                                                                                                                  |

#### Limite do portal: 5 pessoas

O pedido do dono foi "família de até 6 vidas pelo portal". O portal vende no máximo 5 pessoas: Familiar + 2 (`FAMILY_PLUS_2`). Não existe oferta nem slot para a 6ª pessoa (pgTAP "no fifth vacancy"). Por isso o SPIN e o roteador mandam para o consultor a família com 6 pessoas ou mais. Para vender 6 pela EVA é preciso uma oferta `FAMILY_PLUS_3` (+R$ 19,00) e o slot 5 na LSX.

Com `eva.patient_plan_family_extra` desligada (desde 22:53), o contexto de planos do prompt (`eva_finance_mobimedical_prompt_context`) continua listando + 1/+2. Religar a flag no mesmo deploy do trem 3.

### Como o fix A se combina com o hotfix-inbound

O hotfix-inbound passa a conversa da campanha vencida para o SPIN na **mesma** conversa. Ali o lead já aponta para a conversa e o link sai. O fix A cobre os outros casos:

- o cliente escreve para outro chip;
- o lead ficou em outra conversa ativa.

Com `eva.chips_conversa_cliente` ligada, a mesclagem já move o lead para a conversa raiz. O fix A fica como rede de segurança.

## Produção (só leitura, 23/10 ~23h)

- **Catálogo do portal** (`eva_patient_public_plan_catalog`):
  - Individual 39,90 / Duplo 59,90 / Familiar 89,90 / Familiar +1 108,90 / +2 127,90 / Empresa 39,90 por vida (1 a 4).
  - Oferta legada "P.A. Familiar" 99,90 inativa.
  - Flags `eva.patient_plan_family_extra` e `_lsx` ligadas para a MobiMedical às 22:07.
- **SPIN:**
  - Agente `6bffe308` ativo, `agent_clinic_config.enabled`.
  - Escopo `fresh_inbound_continuous` no chip01 até 21/01/2027.
  - Chip01 conectado (uazapi, da empresa). Chip02 desconectado.
- **Prompt do SPIN:** manda transferir "família com mais de 3 pessoas", mas Familiar +1/+2 já está à venda no portal. Decisão do dono: atualizar o prompt (dado em produção) ou manter a transferência.
- **Webhook Asaas:**
  - 503 das 18:08 às 20:53 (`asaas_webhook_config_invalid` json).
  - 200 desde 21:08 (só eventos `ACCESS_TOKEN_*`, ignorados).
  - `eva_finance_asaas_event_inbox` vazio. Nenhum pagamento real ainda.
- **Worker do inbox:** 200 a cada ~1 min desde 20:54.
- **LSX:** `eva_clinic_product_config` enabled, `effect_mode=ACTIVE`, `base_url` portal.mobimedical.com.br, `default_agent_id` = Agente 1. A consulta só exige que o agente exista, não que esteja ativo.
- **Portal:** `GET /api/patient-auth/session` → `{"enabled":true,"state":"anonymous"}`.
- **Link do WhatsApp:** nenhum emitido hoje em produção. O único inbound do dia foi para o Agente 1 (caso F).

## Validação

- **pgTAP novo** `supabase/tests/database/eva_patient_first_access_whatsapp_issue.test.sql` (9 asserções). Rodado no PGlite com stub de pgTAP:
  - sem a migration: 3 NOT OK (DENIED);
  - com a migration: 9/9.
  - O pgTAP real roda no CI.
- **vitest:**
  - `asaas-webhook-auth`, `patient-plan-checkout-edge`, `asaas-payment-inbox-worker-edge-scope`, `finance-sale-checkout-handler`: 35 testes.
  - Os arquivos que leem `process-message/index.ts` ou `eden-v2.ts`, mais fichas Éden e NR-1: 115 testes.
- **Migrations 200100 e 200200** aplicadas no PGlite: catálogo sem regressão; o prompt de 22/10 (md5 igual ao de produção) recebe os dois trechos uma vez só, e a segunda execução só avisa.
  - `closure-release-manifest` e `eva-trem-unico-release-scope`: 12 testes.

## Deploy (para o trem 3)

- **Migrations** `20261024200000`, `20261024200100`, `20261024200200` (domínio `eva_first_access_lead_by_phone_20261024` no pacote PR156). A 200200 altera o prompt do SPIN em produção; o prompt anterior fica no `eva_event_ledger` (`SPIN_PROMPT_REPLACED`).
- **Edge `process-message`:** texto do prompt de cadastro, fichas Éden regeradas (`eden-vendedora.generated.ts`) e `decideSalesRoute` (`_shared/eden-v2.ts`).
- **`_shared/asaas-webhook-auth.ts`:** muda o closure de `asaas-balance-read`, `asaas-payment-inbox-worker`, `asaas-webhook`, `eva-finance-sale-checkout` e `eva-patient-plan-checkout`.
  - Em produção (`EVA_ASAAS_ENVIRONMENT=production`) o comportamento é idêntico.
  - Pode ficar em `edgeFunctionsDeferred` como homologação, igual ao #655.

## Não feito / próximos

- **B:** CTA final do acesso limitado → `/login?cadastro=1` com texto "Criar minha conta e escolher o plano". Ou o SPIN manda direto o cadastro, com perda do vínculo lead↔desafio. Decisão do dono e do f2-portal.
- **Homologação ponta a ponta:**
  1. aplicar as migrations até o `main`;
  2. registrar a conta sandbox em `private.eva_finance_asaas_sandbox_accounts` (#655);
  3. `EVA_ASAAS_ENVIRONMENT=sandbox`;
  4. publicar o web de homologação (DNS + container).
     Exige o "sim" do dono (docs/empresa/homologacao.md §2).
- **Sem teste ponta a ponta automático** WhatsApp → portal → PIX → LSX. As emendas 7→8 (baixa → LSX) só têm pgTAP isolado e unit com mocks.
