# Redesign do portal do paciente sobre o upstream de 26/10

Base: `f5bc19a` (eva-disparador baixado em 26/10, sobre a base de 19/10 `7b55056`). O conteúdo de
`src/` é idêntico ao `main` do GitHub em `468bf8b` (PR #918, trem 28); a única diferença do ZIP são
58 bits de execução de scripts `.sh`. A branch `portal-redesign-2610-main` traz os mesmos commits
reaplicados sobre `468bf8b`.

Regra seguida: **comportamento, fluxos, dados e textos do upstream vencem**; do redesign vêm só o
sistema visual e a organização da tela. Todo seletor novo continua escopado
(`.patient-portal`, `.patient-auth`, `.patient-public`): CRM, admin e vendedor não mudam.

## O que o upstream mudou no portal desde 19/10

- **Pronto atendimento em um toque** (`renderPaAction`): um só botão para o cartão do Início e para
  o primeiro acesso, com fases “Preparando seu acesso… / Conectando ao médico… / Abrindo a
  consulta…” e “Se não abrir, toque aqui”; consentimento pago **lembrado neste navegador** depois que
  o servidor o grava (`patient-clinic-paid-pa-v1`), com “Rever autorização”.
- **Quem vai ser atendido?**: escolha Titular / Dependente N no próprio cartão; pessoas sem cobertura
  saem da escolha e aparecem explicadas em Dependentes; aba Dependentes só existe com dependentes.
- **Início enxuto**: sem eyebrows, sem subtítulos de página, sem o cartão “Meu cuidado” e sem o
  cartão de agendamento — no lugar, links rápidos (“Agendar consulta”, “Gerenciar dependentes”) e
  “Precisa de ajuda?”. Upgrade de vidas sugerido no Início (“Quer incluir mais vidas?”).
- **Consultas**: preço da especialidade, rótulos de status em português, data dd/mm/aaaa,
  **consulta com especialista paga** (`PatientPaidConsultation`: conferir vaga e valor → gerar PIX →
  “Já paguei” → confirmar horário), agenda e pagamentos lidos só ao abrir a aba.
- **Financeiro**: Pix com QR code e copia e cola (`PatientPixPayment`), “Gerar PIX” para a primeira
  parcela sem cobrança emitida, **upgrade proporcional**, **plano anual com 20% de desconto** e
  **mudança de plano no próximo ciclo**; seleção de planos com Familiar + pessoas adicionais.
- **Perfil**: “Trocar PIN” passa pelo código do WhatsApp; cartão LGPD (pedir cópia/exclusão).
- **Acesso**: cadastro de celular para contas antigas que entraram por e-mail
  (`PatientPhoneEnrollment`), tempos de reenvio de código (`patient-otp-timing`), primeiro acesso que
  leva a “Criar minha conta e escolher o plano”, página da empresa com “Próximo passo” pelo WhatsApp,
  páginas legais públicas com h1 próprio e links para /planos.
- **Página pública de planos** (`/` e `/planos` no host do paciente), com preços do catálogo aprovado.
- Faixa de botões acima do portal ganhou “Trocar PIN”.
- `eva/PatientAccessLinkCard` é tela **da equipe** (Cliente 360, Diretoria): não foi tocada.

## Como cada conflito foi resolvido

| Conflito                                                                                 | Resolução                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| ---------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Casca do portal (cabeçalho com nav horizontal × sidebar + barra inferior)                | Casca do redesign: sidebar no desktop com “Atendimento agora” e “Emergência? Ligue 192”; barra inferior no celular com “Atendimento” central que só rola/foca o cartão de PA. Itens e regras de exibição (Dependentes só com dependentes, Financeiro só para quem pode ver) são os do upstream.                                                                                                                                                                                                 |
| Faixa “Cadastrar empresa / Trocar PIN / Bloquear acesso” acima do portal                 | Os três vão para o cabeçalho do portal (mesmas rotas e o mesmo `state: { changePin: true }`).                                                                                                                                                                                                                                                                                                                                                                                                   |
| Cartão de PA: checkbox de consentimento (upstream) × consentimento por ação (redesign)   | `renderPaAction` do upstream mantido inteiro (fases, “Se não abrir”, lembrança, “Rever autorização”). A caixa de seleção sai: enquanto o servidor não gravou o consentimento, uma linha sob o botão cita **o mesmo texto do upstream** (“Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento.”” / “…esta consulta gratuita.”), ligada ao botão por `aria-describedby`, com “Saiba mais” → /privacidade. Ver “Consentimento” abaixo. |
| Seletor de beneficiário (chip “Alterar” do redesign) × “Quem vai ser atendido?”          | Fica o do upstream, desenhado como pílulas no cartão navy.                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| Tiles “Meu cuidado” e cartões de agendamento/ajuda (redesign) × links rápidos (upstream) | Fica o upstream (links rápidos + ajuda), com o visual de linhas grandes e ícone em tinta. O “Emergência? Ligue 192” fica em uma faixa no celular (no desktop está na sidebar).                                                                                                                                                                                                                                                                                                                  |
| Títulos com eyebrow e subtítulo (redesign) × títulos enxutos (upstream)                  | Textos do upstream; mantida só a saudação “Olá, {nome}” acima do título do Início.                                                                                                                                                                                                                                                                                                                                                                                                              |
| Lista de consultas (linhas do redesign) × preço, status novos e consulta paga (upstream) | Linhas do redesign com o conteúdo do upstream: `specialtyLabel`, `REQUEST_STATUS`, `requestDate`, aviso de UNKNOWN novo e `PatientPaidConsultation` dentro da linha. Lista mais larga no desktop.                                                                                                                                                                                                                                                                                               |
| Perfil em cartões (redesign) × PIN via WhatsApp e LGPD (upstream)                        | Cartões do redesign; o cartão PIN passa a ter o link “Trocar PIN” do upstream (sem formulário) e entra o cartão “Privacidade e seus dados”.                                                                                                                                                                                                                                                                                                                                                     |
| Páginas legais públicas                                                                  | Moldura `PatientAuthLayout` com o `standalone` e os links do upstream.                                                                                                                                                                                                                                                                                                                                                                                                                          |
| Empresa, primeiro acesso                                                                 | Moldura do redesign; todo o conteúdo novo do upstream preservado (diff sem espaços = só o invólucro).                                                                                                                                                                                                                                                                                                                                                                                           |
| Rodapé                                                                                   | Texto do upstream (“MobiMedical · Saúde Digital, Cuidado Real.”) no estilo do redesign.                                                                                                                                                                                                                                                                                                                                                                                                         |

## Trava `padrao-eva` (cores)

O upstream ganhou `scripts/padrao-eva-check.mjs` (CI, `bun run padrao`): cor literal só em
`src/styles.css`. Os valores dos tokens do paciente (`--mm-*`, claro e escuro) foram para o fim de
`src/styles.css`, numa seção **escopada** a `.patient-portal`, `.patient-auth` e `.patient-public`
(nenhuma regra nova vale fora dessas classes); `patient-tokens.css` ficou com as fontes e os
controles compartilhados. Resultado: `padrao-eva: ok`, e o legado de `corSolta` de
`patient-portal.css` caiu de 63 para 13 (a baseline não foi regravada; o dono decide rodar
`--atualizar`).

## Telas novas do upstream redesenhadas

- **Página pública de planos** (`patient-public.css`): barra com logo, hero navy, chamada da consulta
  grátis, cartões de plano, regras de pagamento com marcadores, rodapé com links de 44 px; estados de
  carregando (esqueleto) e erro. Acrescentado “Emergência? Ligue 192” no hero.
- **Cadastro de celular** (`PatientPhoneEnrollment`): moldura de acesso.
- **Upgrade / anual / mudança de plano**: subcartões dentro de “Meu plano”.
- **Pix**: QR com margem branca nos dois temas, campo copia e cola, botões no padrão.
- **Consulta paga**: bloco sob divisória tracejada dentro da linha da solicitação.
- **Fases do PA** e **consentimento lembrado**: linhas de status/nota dentro do cartão navy.

Nos componentes do upstream só foram acrescentados nomes de classe (`patient-plan-subsection`,
`patient-paid-consultation`); comportamento, textos e chamadas ficaram iguais.

## Consentimento (reverificado no código novo)

- Pago: `startEmergencySession` → `setPaidConsent(true)` → `paidPreparation.mutate()` →
  `useClinicPatientPaidPreparation` chama `eva_patient_clinic_paid_prepare` com
  `{ p_consent_accepted: true }`; no sucesso o upstream grava a lembrança local como antes.
- Gratuito: `setTrialConsent(true)` → `useClinicPatientTrial` → `eva_patient_clinic_trial_prepare`
  com `{ p_consent_accepted: true }`.
- Consentimento lembrado: botão sem linha de autorização (nota “já autorizado” + “Rever autorização”,
  como no upstream); depois de “Rever”, a linha volta a citar o texto antes do próximo toque.
- A consulta paga com especialista (`PatientPaidConsultation`) e os PIX não pedem consentimento
  clínico no upstream; nada foi acrescentado ou retirado ali.
- Testes: `patient-paid-portal-runtime`, `patient-trial-portal-runtime`,
  `patient-portal-request-budget`, `clinic-request-feedback` e os e2e `closure-journeys` /
  `mobimedical-sale-journey` agora conferem a linha (descrição acessível) em vez da caixa.

## Prévia local

```sh
pnpm install
pnpm exec vite --config vite.patient-preview.config.ts   # http://127.0.0.1:4188
```

Estados novos: `/login?s=phone`, `/cliente/saude?s=remembered`, `/cliente/saude?s=pix` (Financeiro →
Gerar PIX), `/planos`, `/planos?planos=erro`; em `?s=paid`, Consultas mostra as três situações da
consulta paga e Financeiro mostra upgrade/anual/mudança. Tocar em “Iniciar” fica em “Preparando seu
acesso…” (nada sai da máquina). Dados, QR e código Pix são fictícios e não pagáveis.

## Capturas

`antes/` (upstream como está) e `depois/` — 32 telas × `-mobile` (390×844) e `-desktop` (1440×900),
página inteira; `comparativo/` lado a lado (JPG). 01–12 acesso/legais/planos públicos, 13–22 Início
em cada estado, 23–24 Consultas (e PIX da consulta), 25 Dependentes, 26–28 Financeiro (planos, sem
plano, Gerar PIX), 29 Perfil, 30 Empresa, 31–32 tema escuro.

## Não verificado

- E2E Playwright (`bun run test:e2e` exige Linux com `unshare`/`iptables`): os dois specs foram
  ajustados no texto, não executados.
- Telas reais com BFF/Supabase/LSX/Asaas: só a prévia com dados fictícios.
