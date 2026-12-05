# Clínica na EVA — contrato do trem (somente leitura)

Backoffice da operação MobiMedical, na rota `/clinica`, operado só pela Diretoria
(papel `c_level`). Mesma forma de `/mobipedidos`: casca com abas, cada aba é uma rota.

Regra de divisão: Clínica opera o serviço de saúde depois da venda. Lead, venda e ficha
ficam em Clientes; cobrança e reembolso em Financeiro; planos, preços e degustação em
Produtos. A Clínica mostra atalho para lá, sem copiar a regra.

Este trem não tem ação nova que mude dado. As formas de ajuste que já existem em `/clinica`
continuam iguais. Resolver pendência pela tela é o trem seguinte.

## Dados de saúde (LGPD)

Prontuário, diagnóstico, CID, queixa, conduta e conteúdo de consulta **nunca** entram nestas
RPCs nem nas telas. Só status operacional. CPF sai mascarado do banco (`***.***.***-45`, como na cortesia) e
telefone não sai. A tela não recebe CPF completo.

## Flag

`eva.clinic_backoffice`, nasce OFF. Desligada, `/clinica` abre a página de hoje e as rotas
filhas redirecionam para `/clinica`. Ligada, `/clinica` abre a casca com as abas.

## Frentes e donos

| Frente      | Dono de                                                                                                                                                                                                | Não toca             |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------- |
| DB          | `supabase/migrations/20261106171000_eva_clinic_backoffice_read.sql`, `supabase/tests/database/eva_clinic_backoffice.test.sql`                                                                          | `src/`               |
| Casca       | `src/lib/eva/v11/modules.ts`, `planned-routes.tsx`, `planned-route-pages.ts`, `src/lib/eva/c-level-spaces.ts`, `src/components/eva/clinica-gestao/Shell.tsx`, `src/pages/v11/ClinicaGestaoV11Page.tsx` | abas, migrations     |
| Pendências  | `src/components/eva/clinica-gestao/PendenciesTab.tsx`                                                                                                                                                  | rota/menu, migration |
| Pacientes   | `src/components/eva/clinica-gestao/PatientsTab.tsx`                                                                                                                                                    | rota/menu, migration |
| Consultas   | `src/components/eva/clinica-gestao/ConsultationsTab.tsx`                                                                                                                                               | rota/menu, migration |
| LSX+Ajustes | `src/components/eva/clinica-gestao/{LsxTab,SettingsTab}.tsx`, seções extraídas, `src/pages/v11/ClinicAdminWorkspaceV11Page.tsx`                                                                        | rota/menu, migration |

Cada frente também é dona do próprio teste em `tests/unit/clinica-gestao-<frente>.test.tsx`.

Cliente tipado pronto: `src/lib/eva/clinic-backoffice.ts`. Não mudar a forma; mudança de
contrato passa pela coordenação. As abas já existem como arquivo mínimo com `export default`:
a frente dona preenche, a casca importa por `lazy`.

## Rotas

- `/clinica` → Visão geral (`ClinicaGestaoResumo` + `ClinicOwnerPanel`)
- `/clinica/pendencias`, `/clinica/pacientes`, `/clinica/consultas`, `/clinica/lsx`, `/clinica/ajustes`

## Acesso

Só Diretoria. A frente DB cria `private.eva_clinic_backoffice_require(p_empresa uuid)`:
exige `auth.uid()`, papel `c_level` e vínculo com a empresa, usando o mecanismo que a EVA já
usa (documentar qual no comentário). Sem acesso → `raise exception 'CLINIC-BACKOFFICE-403'
using errcode = '42501'`. A tela mostra "Você não tem acesso à gestão da Clínica.".

## RPCs (schema `public`, leem `public` e `private`)

Todas `security definer` com justificativa, `set search_path = ''`, `stable`,
`revoke all ... from public, anon`, `grant execute ... to authenticated`. Dinheiro em centavos.
Datas ISO 8601; "hoje" em `America/Sao_Paulo`. Campo sem fonte → `null` (a tela mostra
"sem dado"), nunca número inventado. Status do cliente sai de `public.eva_client_status`.
Limite máximo 200 em toda lista.

As formas exatas estão nos tipos de `src/lib/eva/clinic-backoffice.ts`:

- `eva_clinic_backoffice_pendencies(p_empresa uuid, p_limit int default 100)`
- `eva_clinic_backoffice_patients(p_empresa uuid, p_search text default null, p_status text default null, p_limit int default 50, p_offset int default 0)`
- `eva_clinic_backoffice_consultations(p_empresa uuid, p_status text default null, p_days int default 30, p_limit int default 50, p_offset int default 0)`
- `eva_clinic_backoffice_lsx_health(p_empresa uuid)`

### Fontes de Pendências

Fonte principal: `public.eva_data_quality_issues` com `status in ('OPEN','ACKNOWLEDGED')` e
código clínico (`clinic_session_reconcile_required`, `clinic_session_lsx_cancel_required` e os
demais que a frente DB achar). Somar sync `UNKNOWN` em `private.eva_clinic_financial_syncs`,
reembolso de desistência, falha de cancelamento no Asaas e duplicados da LSX quando houver
fonte confiável. Fonte não encontrada fica fora e é citada no relatório da frente. `title` sai
em português de negócio, sem código técnico. Ordem: severidade, depois valor, depois idade.

## Padrão

Seguir `docs/PADRAO-EVA.md`. Na tela é "Diretoria", nunca "C-Level". Três estados (carregando,
vazio, erro), 375 px e 1440 px, tabela vira cartão no celular (`ResponsiveTable`), blocos de
`src/components/eva/ds`, só tokens de cor, nenhum UUID ou código técnico visível.
