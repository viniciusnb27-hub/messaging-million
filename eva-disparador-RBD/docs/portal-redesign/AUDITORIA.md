# Portal do paciente MobiMedical — auditoria de UX (antes)

Data: 24/10/2026 · Base: commit `7b55056` (cópia local isolada do `eva-disparador`).
Evidência: `docs/portal-redesign/antes/*-mobile.png` (390 × 844) e `*-desktop.png` (1440 × 900),
capturadas na prévia local (`vite --config vite.patient-preview.config.ts`, dados fictícios, sem
servidor, Supabase, LSX, Asaas ou WhatsApp). 24 telas × 2 tamanhos.

## Mapa do que roda no host do paciente

`paciente.yattatecnologia.com` → `App.tsx` → `PatientAuthProvider` + `PatientNativeRoutes`
(white-label: só a marca MobiMedical; nenhum componente exibe LSX).

| Rota                                   | Componente                                                                                                                                                            | Telas capturadas |
| -------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `/login`                               | `PatientNativeLogin` (`PatientNativeAuth.tsx`) + `PatientRegistrationEntry` + `clinic/PatientSelfRegistrationForm`                                                    | 01–05            |
| `/primeiro-acesso`, `/entrada-clinica` | `PatientLimitedFirstAccess`                                                                                                                                           | 06               |
| `/cliente/saude`                       | `PatientPrivacyGate` → `PatientTermsGate` → `ClientHealthPortalPage` (+ `PatientAccountPanels`, `PatientPlansPanel`, `PatientPlanSelector`, `PatientFinanceSections`) | 07–08, 10–22, 24 |
| `/cliente/empresa`                     | `PatientCompanyPendingPage`                                                                                                                                           | 23               |
| `/privacidade`, `/termos`              | `PatientPrivacyPolicyPage`, `PatientTermsOfUsePage`                                                                                                                   | 09               |
| `/reset-password`                      | `PatientRecoveryEntry`                                                                                                                                                | — (texto curto)  |

Fora do escopo (host administrativo): `FirstAccessPage`, `ClinicEntryPage`, `Login` da equipe,
CRM, admin, vendedor.

## Problemas encontrados

### P1 — Duas linguagens visuais diferentes

- **Acesso (login, PIN, WhatsApp, cadastro, primeiro acesso, aceites, empresa)** usa o tema
  administrativo da EVA (Montserrat, botões pílula, fundo degradê da equipe) e **não mostra o
  logo MobiMedical** (01–09, 23). O paciente só vê a marca depois de entrar.
- **Portal** usa outro sistema (`patient-portal.css`), com fonte, raios e botões diferentes.
- `patient-portal.css` acumulou camadas de sobrescrita (o mesmo seletor redefinido até 4 vezes,
  `!important`, 3 blocos `@media (max-width: 760px)` separados), o que dificulta manter.

### P1 — Navegação e casca

- Faixa solta acima do portal com “Cadastrar empresa” e “Bloquear acesso” (fora do cabeçalho,
  estilo administrativo, ocupa a primeira dobra no celular) (10, 18–22).
- Celular: barra inferior com 5 abas de mesmo peso; a ação mais importante — **pronto
  atendimento** — não tem atalho fixo, e o rótulo “Dependentes” aperta a barra em 320–375 px.
- Desktop: navegação horizontal com sublinhado fino; não há área persistente para o atendimento
  agora, ajuda ou emergência.
- O cabeçalho da página repete o slogan como “eyebrow” em todas as abas (ruído) e o botão
  “Atualizar” vira só ícone no celular sem rótulo visível.

### P1 — Hierarquia da tela inicial

- O cartão de pronto atendimento ocupa ~900 px no celular; o botão principal fica abaixo da dobra
  e a lista “Clínico geral / Pediatra…” ganha o mesmo peso que a ação.
- Botão principal desabilitado (antes do consentimento) tem contraste baixo e parece quebrado
  (10, 11): o paciente não entende que precisa marcar a caixa acima.
- Caixa de consentimento nativa de 13 px, encostada ao texto, sem área de toque de 44 px.
- “Meu cuidado” mostra contadores sem contexto (“Benefícios ativos 1”); não há resumo útil.

### P2 — Estados de carregamento, vazio e erro

- Carregamento é só texto (“Conferindo seu acesso…”, “Conferindo a Política…”) em tela vazia, sem
  marca nem esqueleto (16, e gate de política); o layout “pula” quando os dados chegam.
- Erro de acesso clínico usa a mesma caixa cinza dos avisos informativos (15); só a borda muda.
- Lista vazia de consultas é um parágrafo centralizado sem ícone nem próximo passo.
- Estados de status das consultas exibem o código cru (`CONFIRMED`) em caixa alta (18).

### P2 — Formulários

- Consultas: `select`s sem rótulo visível (apenas `aria-label`); data em formato ISO
  `2026-11-04` na lista; botão “Solicitar consulta” desabilitado com contraste baixo.
- Perfil: e-mail, PIN, tema, bloquear e sair empilhados em uma única coluna sem agrupamento; botões
  secundários de larguras diferentes (22).
- Login/cadastro: rótulos sem espaçamento do campo, mensagens de erro (`role="alert"`) sem cor
  nem ícone, links “Política/Termos” sublinhados soltos.

### P2 — Acessibilidade e toque

- Vários alvos < 44 px no acesso (botões `h-9` = 36 px, links de texto, rádios 13 px).
- Foco visível inconsistente: portal usa contorno de 3 px; telas de acesso usam anel de 1 px do
  tema da equipe, quase invisível no fundo claro.
- Texto auxiliar `#526973` sobre `#e3f4f5` em avisos fica perto do limite AA para 14 px.
- `prefers-reduced-motion` só é tratado no portal, não no acesso.

### P3 — Detalhes

- Fonte declarada `Inter` não é carregada (cai para fonte do sistema; aparência varia por
  aparelho). O site MobiMedical usa Manrope/Inter.
- Rodapé duplica o slogan já presente no logo.
- Tema escuro do portal é bom, mas o acesso não acompanha a preferência.

## O que já está bom e deve ser preservado

- Textos de conformidade: consentimento explícito antes do PA, “Nenhum benefício será
  presumido”, Pix não confirma pagamento, aviso de bloqueio em 1 minuto, LGPD/Termos com aceite.
- Retornos do atendimento (`patient-clinic-return`) só orientam, nunca provam consulta.
- Navegação acessível: link “Ir para o conteúdo”, `aria-current`, `aria-live` nas mensagens.
- Tamanho de texto generoso para o público (manter ≥ 16 px no corpo).
