# LSX: conferência local de fontes — 2026-09-05

Escopo: leitura de Éden, handoff e candidato `eva-disparador-voice-mobimedical-rollout`. Nenhuma chamada ao fornecedor, recheck, acesso ao navegador, mudança de credencial ou efeito externo. A presença de wrappers não comprova funcionamento remoto.

## Evidência disponível

- `../HANDOFF-EVA-LSX-MOBIMEDICAL-IMPLEMENTACAO-UNIFICADA-20260904.md:109–157` registra leitura autenticada em 02/09/2026 de `https://mobimedicaltelemedicina.lsxmedical.com/painel/api/`, com base documentada `https://portal.mobimedical.com.br/api/clinic/`. Trata-se de registro histórico, não conferência atual da documentação.
- `docs/eden/EDEN-EVA-CLINIC-NATIVE-PR156-OVERRIDE-20260818.md:14,67` estabelece a autoridade EVA e a mediação de operações, incluindo magic link. É requisito arquitetural, não prova de capacidade técnica do fornecedor.
- `docs/eden/juridico/EDEN-JURIDICO-LSX-TELEMEDICINA-20260819.md:43–52` identifica o contrato white-label e orienta manter o PDF original fora do Git.
- `docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml:23–34` referencia o contrato e seu hash; não apresenta protocolo de sala incorporada ou SSO.

## Contratos registrados no handoff

- `POST login-patient/`: login por CPF no adapter existente.
- `POST scheduling/create-consultation/`: referências, horário com fuso e `patient_link` na resposta documentada.
- `POST create-emergency-consultation/`: `{cpf, external_url?}`; resposta documentada com `magic_link`, `consultation_code`, `created`, `expires_at`, `external_url`.
- PA pode reutilizar uma consulta aberta. O link vale enquanto a consulta estiver aberta; nova solicitação pode substituir a URL de retorno.
- Código/status na query de retorno não constituem recibo clínico ou financeiro.
- Não foram comprovados: sala de vídeo incorporável, iframe, SSO sem redirecionamento, webhook clínico, cancelamento/remarcação ou API de prontuário/prescrição.

White-label contratual e uma base API em domínio MobiMedical não provam que a sala/sessão também opera integralmente nesse domínio.

## Candidato antigo: reaproveitamento e limites

Referências abaixo são relativas a `../eva-disparador-voice-mobimedical-rollout/`, preservado sem edição.

| Arquivo                                                         | Evidência                                             | Limite                                                                       |
| --------------------------------------------------------------- | ----------------------------------------------------- | ---------------------------------------------------------------------------- |
| `supabase/functions/_shared/mobmedical.ts:133–143`              | Wrapper `loginPatient`                                | Não prova entrega autenticada de sessão no portal                            |
| `supabase/functions/_shared/mobmedical.ts:290–309`              | `EmergencyConsultationInput` e wrapper POST PA        | Precisa de testes do contrato e resultado; pode criar efeito externo         |
| `supabase/functions/eva-lsx-integration/index.ts:98–108`        | Retorno definido pelo servidor                        | Opcional e limitado a Yatta; não satisfaz o requisito de domínio MobiMedical |
| `supabase/functions/eva-lsx-integration/index.ts:123–125`       | Magic link prod bloqueado com `verification_required` | Entrega ao paciente não implementada                                         |
| `supabase/functions/eva-lsx-integration/index.ts:69–76,155–160` | Sanitização operacional                               | Exclui magic link/patient link; criação de PA não entrega acesso             |

Não transplantar o gateway inteiro: sua criação direta de consulta contornaria o claim atômico da implementação atual.

## Menor plano seguro

1. Conferir documentação autenticada ou confirmação oficial sobre host dos links, custom domain, mecanismo de sessão/incorporação e retorno; não improvisar proxy/iframe.
2. Reaproveitar somente tipos/wrappers pertinentes, com fixtures sanitizadas e testes de respostas inconclusivas; não ligar efeitos.
3. Integrar operações ao serviço governado atual, preservando claim, recibos, identidade e elegibilidade; não abrir caminho paralelo de agendamento.
4. Entrega de sessão deve ser autenticada, delimitada ao beneficiário e compatível com mecanismo oficialmente suportado. A ausência desse suporte permanece impedimento explícito à experiência integral solicitada.
5. Homologação real, publicação, credenciais e ativação aguardam autorização específica. Teste local e documento não são prova de produção.
