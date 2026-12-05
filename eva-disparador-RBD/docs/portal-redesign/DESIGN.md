# Portal do paciente MobiMedical — especificação de design

Objetivo: um portal **calmo, legível e moderno** — superfícies claras e arejadas, cartões
arredondados, uma única cor de destaque (turquesa MobiMedical) e o pronto atendimento sempre a um
toque. Referências do dono (`refs/ref-13…16`) usadas pelo _feel_ (minimalismo, cartões, barra
inferior com ação central, sidebar), não pelas cores.

Escopo técnico: tudo é **escopado ao paciente** (`.patient-portal`, `.patient-auth`). Nenhum token
global (`src/styles.css`) muda; CRM, admin e vendedor não são afetados.

## 1. Tokens

Arquivo: `src/components/patient/patient-tokens.css` (importado só por componentes do paciente).

### Cor — claro

| Token                  | Valor                 | Uso                                                        |
| ---------------------- | --------------------- | ---------------------------------------------------------- |
| `--mm-teal`            | `#00C4C7`             | destaque da marca, botão primário (texto navy, 8,4:1)      |
| `--mm-teal-strong`     | `#00A8B5`             | hover do primário, ícones, gráficos (navy 6,3:1)           |
| `--mm-teal-ink`        | `#007C85`             | texto/link turquesa sobre branco (4,97:1) e tinta (4,51:1) |
| `--mm-tint`            | `#E6F7F8`             | fundos suaves de ícone, item ativo, avisos                 |
| `--mm-navy`            | `#0B1626`             | texto principal, cartão de destaque, botão escuro          |
| `--mm-navy-2`          | `#152238`             | superfícies escuras secundárias                            |
| `--mm-bg`              | `#F4F7F9`             | fundo da página                                            |
| `--mm-surface`         | `#FFFFFF`             | cartões                                                    |
| `--mm-surface-2`       | `#F8FAFB`             | linhas/listas dentro de cartões                            |
| `--mm-line`            | `#E3E9EE`             | bordas                                                     |
| `--mm-line-strong`     | `#CBD5DE`             | bordas de campos                                           |
| `--mm-text`            | `#0B1626`             | texto                                                      |
| `--mm-muted`           | `#46566A`             | texto secundário (7,5:1)                                   |
| `--mm-subtle`          | `#5B6B7E`             | legendas (5,5:1)                                           |
| `--mm-success` / `-bg` | `#0E7A55` / `#E7F6EF` | confirmado                                                 |
| `--mm-warning` / `-bg` | `#8A5300` / `#FFF6E0` | aguardando, atraso                                         |
| `--mm-danger` / `-bg`  | `#B42318` / `#FDEDEC` | erro                                                       |

Escuro (`.patient-dark`): fundo `#0B1626`, cartões `#111C2E`/`#152238`, texto `#EEF3F8`,
secundário `#A9B8C8`, destaque `#00C4C7`, tinta `rgba(0,196,199,.12)`.

Os tokens shadcn (`--primary`, `--background`, `--border`, `--input`, `--ring`, `--radius`) são
redefinidos **dentro** do escopo do paciente para que `Button`/`Input` existentes herdem a marca
sem alterar o componente compartilhado.

### Tipografia

Manrope variável (OFL, servida localmente em `/fonts/manrope/`, permitido pelo host do
paciente), fallback Inter/sistema.

| Papel             | Tamanho / altura / peso                                                    |
| ----------------- | -------------------------------------------------------------------------- |
| Display (hero)    | 34–44 px / 1.05 / 750, `letter-spacing -0.03em`                            |
| H1 página         | 26–30 px / 1.15 / 750                                                      |
| H2 cartão         | 19–20 px / 1.3 / 700                                                       |
| Corpo             | 16–17 px / 1.6 / 500                                                       |
| Secundário        | 15 px / 1.55 / 500                                                         |
| Legenda / eyebrow | 13 px / 1.4 / 700, `letter-spacing .08em`, caixa alta só em rótulos curtos |

Mínimo de 15 px para qualquer texto lido pelo paciente.

### Espaço, raio, elevação

- Grade de 4 px: 4, 8, 12, 16, 20, 24, 32, 40, 56.
- Raios: campo/botão 14 px, item 16 px, cartão 22 px, hero 28 px, pílula 999.
- Sombras: `sm 0 1px 2px rgb(11 22 38/.05)`, `md 0 8px 24px -12px rgb(11 22 38/.14)`,
  `lg 0 24px 48px -20px rgb(11 22 38/.28)` (só hero e ação central).
- Movimento: 160–220 ms `cubic-bezier(.2,.8,.2,1)`; tudo desligado em
  `prefers-reduced-motion`.

## 2. Componentes

### Casca (app shell)

- **Desktop ≥ 1024 px**: barra superior fixa (logo, “Cadastrar empresa”, tema, bloquear, avatar
  “Meu perfil”) e sidebar fixa 272 px (navegação vertical com ícone + rótulo, item ativo em pílula
  turquesa clara, cartão navy **“Atendimento agora”** no rodapé e nota “Emergência? Ligue 192”).
  Conteúdo com saudação, título da seção e “Atualizar”, largura máxima 1120 px.
- **Celular < 1024 px**: barra superior compacta (logo, empresa, tema, bloquear) e **barra
  inferior** com Início · Consultas · **ação central elevada “Atendimento”** · Financeiro · Perfil.
  A ação central é um círculo turquesa de 60 px que leva ao cartão de pronto atendimento.
  “Dependentes” sai da barra no celular e fica no seletor “Alterar” do Início e em um atalho
  “Meus dependentes” no Perfil (no desktop continua na sidebar).
- Mesmo DOM para os dois tamanhos (uma única `<nav>`), só CSS muda: leitores de tela e testes veem
  um único conjunto de botões.

### Cartões

- `patient-card`: branco, borda `--mm-line`, raio 22, padding 24 (20 no celular), sombra `sm`.
- **Hero de pronto atendimento** (compacto; base 26/10): navy com brilho turquesa sutil, título
  “Pronto atendimento.” em uma linha (29/33/36 px), “Quem vai ser atendido?” em pílulas (só com
  dependentes cobertos), botão primário turquesa 54 px com as fases do upstream (“Preparando seu
  acesso…”, “Conectando ao médico…”, “Abrindo a consulta…”). Consentimento por ação: sem caixa de
  seleção; enquanto o servidor não gravou o consentimento, uma linha logo abaixo do botão cita o
  texto do upstream (“Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica
  para preparar meu pronto atendimento.”” + “Saiba mais” → `/privacidade`), ligada ao botão por
  `aria-describedby`. O toque chama o mesmo `p_consent_accepted: true`; depois de gravado, vale a
  nota “já autorizado” + “Rever autorização” do upstream. Coluna lateral com o estado do plano.
- **Links rápidos** (Início, base 26/10): linhas de 64 px com ícone em tinta (“Agendar consulta”,
  “Gerenciar dependentes”), faixa “Precisa de ajuda?” com WhatsApp e, no celular, faixa
  “Emergência? Ligue 192”. Os tiles de status da primeira versão saíram junto com o cartão
  “Meu cuidado” que o upstream removeu.
- **Subcartões de plano** (Financeiro): upgrade, anual e mudança de plano em `--mm-surface-2`,
  raio 16, dentro do cartão “Meu plano”. **Pix**: QR com margem branca, copia e cola em campo
  monoespaçado, “Copiar código” primário.
- **Página pública de planos** (`patient-public.css`): barra com logo, hero navy, cartões de plano
  (1/2/4 colunas), regras de pagamento e links de rodapé de 44 px.

### Linhas de lista

Consultas: ícone da especialidade em tinta, especialidade (700), data `dd/mm/aaaa · hh:mm`,
badge de status à direita. Divisores `--mm-line`; altura mínima 64 px.

### Botões

| Variante     | Visual                                                                |
| ------------ | --------------------------------------------------------------------- |
| Primário     | fundo `--mm-teal`, texto navy 700, raio 14, altura 52 (64 no hero)    |
| Escuro       | fundo navy, texto branco                                              |
| Secundário   | branco, borda `--mm-line-strong`, texto navy                          |
| Texto        | turquesa `--mm-teal-ink`, sublinhado no hover                         |
| Desabilitado | fundo `--mm-line`, texto `--mm-subtle` (legível, não parece quebrado) |

Todos com alvo ≥ 44 px e foco `outline 3px var(--mm-teal-strong)` com `offset 3px`.

### Campos

Altura 52, raio 14, borda `--mm-line-strong`, fundo branco; foco com anel turquesa 4 px
translúcido. Rótulo acima (15 px, 650). Erro em texto `--mm-danger` com ícone.
Checkbox/radio 22 px com `accent-color` turquesa e a linha inteira clicável.

### Badges

Pílula 13 px 700, fundo suave + texto escuro do tom (sucesso, aviso, perigo, info). Sem caixa alta
em frases; sem “pílulas de IA” decorativas.

### Avisos

Faixa com ícone à esquerda, título 650 e texto secundário; variantes info (tinta), aviso e erro
(fundo suave do tom + borda do tom).

### Estados vazios

Ícone em círculo de tinta, título curto, frase de próximo passo e ação quando houver.

### Esqueletos

Blocos `--mm-line` com brilho suave (desligado em movimento reduzido) no hero, tiles e lista,
mantendo as mesmas alturas do conteúdo final (sem “pulo” de layout). Mantêm o texto
`role="status"` existente para leitores de tela.

### Acesso (login, PIN, WhatsApp, cadastro, primeiro acesso, aceites, empresa)

`PatientAuthLayout`: no desktop, painel navy à esquerda com logo branco, “Saúde Digital. Cuidado
Real.” e três garantias factuais (consulta por vídeo, dados protegidos/LGPD, emergência → 192);
à direita, cartão branco com o passo atual. No celular, logo no topo e cartão em largura total.
Links de Política/Termos no rodapé do cartão.

## 3. Conformidade (inalterada)

Sem promessas clínicas; emergências → “ligue 192”; não é plano de saúde; nenhuma “imagem
ilustrativa” ou foto; nenhuma marca LSX; todos os textos de consentimento, LGPD, Pix e bloqueio
preservados palavra por palavra.

## 4. Telas que não existem no produto

As referências mostram receitas/documentos e sinais vitais. O portal **não tem** contrato de dados
para isso; não criamos telas nem dados fictícios. O equivalente documental real é o Financeiro
(contratos, faturas, pagamentos).
