# Lead Vault — pacote de promoção e handoff

Este documento registra o pacote local para outro chat concluir a promoção com
segurança. O escopo não inclui Maturador/Aquecimento, Auth, Finance, Voice,
Academy, campanhas reais ou qualquer provider.

## Estado e escopo

- A rota canônica é `/crm/lead-vault`; `/campaigns#lead-vault` permanece como
  compatibilidade e redireciona sem duplicar a tela.
- O Lead Vault usa `LeadDataClient`, com `DEMO` como fallback obrigatório.
  O Node de inteligência é read-only, opt-in independente e default-off.
- A infraestrutura usa boundary same-origin read-only e estados
  `LOCAL_DEMO`, `STALE` e `UNAVAILABLE`; navegador não fornece host, SSH ou
  credencial.
- Segmentos são preparados pelo serviço `segment-service.ts`: contexto
  tenant/C-Level obrigatório, filtros allowlisted, `schemaVersion=1` e
  `externalEffects=false`. A escrita real deve ocorrer somente via command/RPC
  server-side com RLS e auditoria; a UI de campanha permanece inerte.

## Checklist do próximo chat

1. Reconciliar `origin/main`, preservar mudanças alheias e congelar um SHA
   candidato. Não reaplicar migrations Live Map já presentes no remoto.
2. Rodar testes afetados, typecheck, build, format e o gate Éden. Confirmar
   que nenhum diff contém secrets, migration remota, provider ou efeito externo.
3. Revisar o command/RPC de segmento em ambiente isolado: capability própria,
   tenant scoping, idempotência, auditoria e respostas negativas para contexto
   ausente, filtro inválido e `externalEffects=true`.
4. Somente com autorização explícita, abrir PR, aguardar CI no mesmo SHA e
   publicar o worktree imutável. Registrar PR, CI, deploy, `/readyz` e
   `x-eva-release` neste handoff.
5. Fazer smoke autenticado de CRM, compatibilidade e Infraestrutura. Manter
   Node, coletores VPS e flags reais desligados até uma janela posterior.

## Recibos

| Item                        | Valor    | Evidência            |
| --------------------------- | -------- | -------------------- |
| SHA candidato               | pendente | `git rev-parse HEAD` |
| PR/CI                       | pendente | URL e workflow       |
| Deploy                      | pendente | release imutável     |
| `/readyz` / `x-eva-release` | pendente | resposta pública     |
| Smoke autenticado           | pendente | rota e horário       |

## Critério de conclusão

Considerar o pacote pronto apenas quando o SHA publicado, o header de release,
os gates locais/CI e o smoke autenticado forem reconciliados. Dados reais do
Intelligence Node e observações privadas dos VPS continuam sendo uma etapa
separada, com nova autorização e novo recibo.
