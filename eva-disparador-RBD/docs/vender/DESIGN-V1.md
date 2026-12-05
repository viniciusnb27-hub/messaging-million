# Design do modo vendedor (Trem V1 "Eva Vende")

> **Nota (V2):** a paleta (§2) e a casca (§8.1) deste documento foram substituídas pelo [DESIGN-V2.md](./DESIGN-V2.md). O resto (princípios, tipografia, estados, toque, componentes 8.2 a 8.6) continua valendo, com os ajustes do V2.

Vale só para as telas do modo vendedor (`/vender*` e os componentes em `src/components/eva/vender/`). As outras telas da Eva continuam no design system v11. Dono do design: Frente A. Dúvida ou exceção: peça à Frente A, não invente estilo novo.

Regras do CI que continuam valendo: cor só por token registrado em `src/styles.css` (`:root` = escuro, `.light` = claro, e `@theme inline`), sem `#hex`/`rgb()`/`bg-red-500`, sem `style` com cor solta (só `var(--eva-v-*)`), e `bun run padrao` passando.

## 1. Princípios

1. **Operacional.** A tela responde "o que eu faço agora?". Cada cartão tem uma ação principal e um motivo de uma frase. Nada de painel decorativo, gráfico enfeitado ou KPI que não leve a uma ação.
2. **Calmo.** Superfície plana, sem blur, sem gradiente, sem brilho, sem sombra pesada. Só existe uma cor forte, a de ação. Alerta aparece só quando pede ação.
3. **Denso onde importa.** Na fila e na conversa, muita informação útil por centímetro (nome, produto, motivo, prazo, não lidas). Nos formulários, campos grandes e poucos por vez.
4. **Mínimo de digitação.** Escolher em vez de digitar: chips, presets ("Amanhã 9h") e campos já preenchidos pela IA, que aparecem marcados com "da IA, confirme".
5. **O polegar manda no celular.** A ação principal fica embaixo, ao alcance do polegar. O topo é só leitura.

## 2. Cor (oklch)

Uma cor de ação. As três cores de produto são **só marcador**: ponto, barra de 3 px ou ícone. Nunca servem de fundo de área grande nem de cor de texto. Estado nunca aparece só por cor: sempre há ícone ou texto junto.

| Token                         | Escuro (`:root`)             | Claro (`.light`)            | Uso                                                        |
| ----------------------------- | ---------------------------- | --------------------------- | ---------------------------------------------------------- |
| `--eva-v-surface`             | `oklch(0.17 0.03 250)`       | `oklch(0.975 0.005 240)`    | Fundo da página                                            |
| `--eva-v-surface-raised`      | `oklch(0.215 0.032 250)`     | `oklch(1 0 0)`              | Cartão, barra lateral, barra inferior, folha               |
| `--eva-v-surface-sunken`      | `oklch(0.145 0.028 250)`     | `oklch(0.95 0.008 240)`     | Campo de busca, trilho da linha do tempo, área de mensagem |
| `--eva-v-border`              | `oklch(0.3 0.03 250)`        | `oklch(0.885 0.012 240)`    | Borda de 1 px de cartão, divisória                         |
| `--eva-v-action`              | `oklch(0.76 0.13 200)`       | `oklch(0.5 0.12 210)`       | Botão principal, item ativo, foco                          |
| `--eva-v-action-foreground`   | `oklch(0.16 0.03 250)`       | `oklch(0.99 0.002 230)`     | Texto sobre a cor de ação                                  |
| `--eva-v-action-soft`         | `oklch(0.76 0.13 200 / 16%)` | `oklch(0.5 0.12 210 / 10%)` | Chip selecionado, linha em foco na lista                   |
| `--eva-v-product-mobimedical` | `oklch(0.76 0.13 190)`       | `oklch(0.52 0.11 190)`      | Marcador MobiMedical                                       |
| `--eva-v-product-mobipedidos` | `oklch(0.79 0.15 70)`        | `oklch(0.58 0.15 55)`       | Marcador MobiPedidos                                       |
| `--eva-v-product-freemobi`    | `oklch(0.74 0.15 305)`       | `oklch(0.5 0.17 305)`       | Marcador FreeMobi                                          |

Texto: `text-foreground` (principal) e `text-muted-foreground` (apoio); os dois já passam AA nos dois temas. Para sucesso, alerta e perigo, use os tokens que já existem (`--success`, `--warning`, `--destructive` e as classes `eva-tone-*`), sempre com ícone.

Contraste mínimo (WCAG AA): texto 4,5:1, texto grande e marcador 3:1. O texto sobre a cor de ação passa de 4,5:1 nos dois temas: escuro L 0,16 sobre L 0,76 e claro L 0,99 sobre L 0,50. Os marcadores de produto passam de 3:1 contra `surface` e `surface-raised` nos dois temas.

Contraste medido (conversão oklch → sRGB, fórmula WCAG 2.1):

| Par                                   | Escuro | Claro  |
| ------------------------------------- | ------ | ------ |
| Texto de ação sobre `action`          | 9,5:1  | 5,3:1  |
| `foreground` sobre `surface`          | 17,8:1 | 16,5:1 |
| `muted-foreground` sobre `surface`    | 7,7:1  | 7,9:1  |
| `action` (anel/barra) sobre `surface` | 9,4:1  | 5,1:1  |
| Marcador MobiMedical sobre `surface`  | 9,4:1  | 4,7:1  |
| Marcador MobiPedidos sobre `surface`  | 9,6:1  | 4,2:1  |
| Marcador FreeMobi sobre `surface`     | 7,8:1  | 6,1:1  |

Classes Tailwind: `bg-eva-v-surface`, `bg-eva-v-surface-raised`, `bg-eva-v-surface-sunken`, `border-eva-v-border`, `bg-eva-v-action`, `text-eva-v-action-foreground`, `bg-eva-v-action-soft`, `ring-eva-v-action`, `bg-eva-v-product-*` e `text-eva-v-product-*` (este só em ícone).

## 3. Tipografia

Montserrat (já global). Números com `tabular-nums` (valores, horas, contadores).

| Papel                     | Classe                                | Tamanho / altura | Peso    |
| ------------------------- | ------------------------------------- | ---------------- | ------- |
| Título da tela            | `text-xl font-semibold`               | 20 / 28          | 600     |
| Título de seção           | `text-base font-semibold`             | 16 / 24          | 600     |
| Nome no cartão            | `text-[15px] font-semibold`           | 15 / 22          | 600     |
| Corpo                     | `text-sm`                             | 14 / 20          | 400     |
| Apoio, motivo, metadado   | `text-[13px] text-muted-foreground`   | 13 / 18          | 400–500 |
| Rótulo de navegação, chip | `text-xs font-medium`                 | 12 / 16          | 500     |
| Valor em destaque         | `text-2xl font-semibold tabular-nums` | 24 / 32          | 600     |

O corpo nunca fica abaixo de 14 px no celular, e o texto nunca abaixo de 12 px. Sem texto todo em maiúsculas, com uma exceção: o sobretítulo `text-xs font-medium uppercase tracking-wide`, no máximo um por tela.

## 4. Espaçamento, raios, elevação, ícones

- **Grade de 4 px.** Margem lateral da página de 16 px no celular (`px-4`) e 24 px no desktop (`sm:px-6`). Entre cartões, 8 px (`gap-2`) na fila e 12 px (`gap-3`) no resto. Dentro do cartão, `p-3` (12 px) no celular e `p-4` no desktop. Entre seções, `gap-6`.
- **Raios.** Cartão `rounded-xl` (12 px), folha `rounded-t-2xl` (16 px), botão e campo `rounded-lg` (10 px), chip `rounded-full`.
- **Elevação.** Sem sombra no cartão: o que separa é a borda de 1 px `border-eva-v-border` mais o fundo `surface-raised`. A folha e o diálogo usam só a sombra padrão do componente e o fundo escurecido. A barra inferior e a barra de ação fixa usam borda superior de 1 px, sem sombra.
- **Ícones.** `lucide-react`, traço padrão, 20 px (`size-5`) em navegação e ação e 16 px (`size-4`) dentro de texto e chip. Ícone sozinho sempre com `aria-label` no botão. Ícone decorativo com `aria-hidden`.

## 5. Estados

| Estado       | Regra                                                                                                                                                                                            |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Carregando   | `Skeleton` no formato do conteúdo (3 cartões de 72 px na fila). Nunca tela em branco nem spinner de página inteira. Botão em ação: texto vira verbo no gerúndio ("Enviando…") e fica `disabled`. |
| Vazio        | `EmptyState` com título e o próximo passo ("Nenhum lead novo. Que tal revisar os que esfriaram?" + botão).                                                                                       |
| Erro         | `ErrorState` em português, sem detalhe técnico, com "Tentar novamente". Uma leitura que falhou não derruba o resto da tela.                                                                      |
| Desabilitado | `opacity-50 cursor-not-allowed` e o motivo em texto ao lado ou em `title` ("Escolha um plano primeiro").                                                                                         |
| Foco         | `focus-visible:ring-2 ring-eva-v-action ring-offset-2 ring-offset-eva-v-surface`, em todo elemento interativo. Nunca `outline-none` sem anel.                                                    |
| Selecionado  | Fundo `bg-eva-v-action-soft`, borda `border-eva-v-action` e ícone de check. Nunca só a cor.                                                                                                      |

## 6. Movimento

Discreto e curto: de 120 a 200 ms, `ease-out`. Usado só para entrada de folha e diálogo, troca de aba e cartão que sai da fila (opacidade + 4 px). Nada piscando, nada em loop, exceto o pulso do pagamento ao vivo (§8.6). Com `prefers-reduced-motion: reduce`, tudo vira troca imediata (`motion-reduce:transition-none motion-reduce:animate-none`).

## 7. Toque (celular) e densidade (desktop)

**Celular (375 px):**

- Alvo de toque ≥ 44×44 px (`min-h-11 min-w-11`). Entre alvos vizinhos, ≥ 8 px.
- Zona do polegar: a ação principal da tela fica na **barra de ação fixa**, logo acima da barra inferior. Ela tem 64 px, `px-4 py-3`, botão de largura total e altura 44 px. Ações secundárias vão para "Mais" ou para uma folha.
- Uma coluna e nenhuma rolagem lateral. Tabela vira cartões.
- Teclado: campo de telefone com `inputMode="tel"`, CPF e CNPJ com `inputMode="numeric"` e e-mail com `type="email"`.

**Desktop (≥ 1024 px):**

- Barra lateral de 88 px. Conteúdo com até 1280 px.
- Duas colunas: no Hoje, fila (420 px) + prévia do lead; no Cockpit, conversa + painel de venda (380 px). Uma coluna só abaixo de 1024 px.
- Atalhos: `Ctrl/⌘+K` abre a paleta (Frente B); `J`/`K` andam na fila; `Enter` abre; `Esc` fecha a folha. O atalho aparece no `title` do botão.

## 8. Componentes

### 8.1 SellerShell (Frente A)

- **Topo:** 48 px, `surface-raised`, borda inferior. Tem a marca "Eva Vende" e, à direita, um slot de ação de até 1 botão de ícone de 44 px. Logo abaixo vem o slot `openLeadsBar`.
- **Celular:** barra inferior fixa com 64 px + área segura, `surface-raised` e borda superior. São 5 itens de largura igual (Hoje, Conversas, Carteira, Vendas, Mais), com ícone de 20 px, rótulo de 12 px e 56 px de altura. O item ativo tem fundo `action-soft`, ícone e texto em `foreground` e uma barra de 3 px `action` no topo. Usa `aria-current="page"`.
- **Desktop:** barra lateral de 88 px com itens de 64 px de altura (ícone + rótulo embaixo) e o mesmo destaque de ativo, mas com a barra de 3 px à esquerda.
- Conteúdo com `pb` suficiente para não ficar sob a barra inferior (88 px + área segura).

### 8.2 BottomSheet (Frente A)

- **Celular:** sobe do pé da tela e ocupa até 90 % da altura. Tem `rounded-t-2xl`, uma alça de 36×4 px centralizada no topo e um título de 16/24 semibold. O corpo rola. O rodapé de ação fica fixo, com botão de largura total de 44 px.
- **Desktop (≥ 768 px):** vira um diálogo centralizado de até 512 px (`max-w-lg`) e até 85 % da altura, com o mesmo conteúdo. O botão principal fica à direita.
- Fechar com `Esc`, com toque fora ou pelo botão "Fechar" (44 px). O foco volta para quem abriu.

### 8.3 LeadCard (Frente B)

- Altura mínima de 72 px, `p-3`, `rounded-xl`, `surface-raised` e borda. O cartão inteiro é um link de 44 px ou mais, e o botão de ação é separado.
- **Linha 1:** marcador de produto (ponto de 8 px) + nome (15 px, 600, truncado em 1 linha) + prazo à direita (13 px, `tabular-nums`; vencido fica em `text-warning` com ícone de relógio).
- **Linha 2:** motivo (13 px, `muted`, até 2 linhas) e o contador de não lidas (`min-w-5 h-5 rounded-full bg-eva-v-action text-eva-v-action-foreground text-xs`, com `aria-label="3 mensagens não lidas"`).
- **Ação principal:** botão de 44 px à direita (desktop) ou embaixo, em largura total (celular, quando o cartão está aberto). O verbo vem de `primaryAction`: Responder, Enviar proposta, Cobrar, Ligar ou Abrir.

### 8.4 Chips de produto e de plano (Frente D)

- **Chip de produto:** 36 px de altura (com área de toque de 44 px), `rounded-full`, `px-3`, borda de 1 px, ponto de produto de 8 px e o nome em 13/500 `foreground`.
- **Chip de plano:** cartão-chip de 56 px ou mais, `rounded-lg`, com rótulo (14/600), detalhe (12 `muted`) e preço de referência à direita (14/600, `tabular-nums`).
- **Selecionado:** `bg-eva-v-action-soft border-eva-v-action` e ícone de check de 16 px. **Indisponível:** `opacity-50` com a mensagem do adaptador embaixo.
- Grupo com `role="radiogroup"`, cada chip com `role="radio"` e `aria-checked`. As setas trocam de chip.

### 8.5 Linha do tempo da proposta (Frente D)

- Trilho vertical de 2 px `surface-sunken`/`border` à esquerda. Cada passo é um nó de 12 px seguido do texto, com 16 px de espaço vertical entre passos.
- Passos: Rascunho → Enviada → Aceita → Paga/Confirmada (e Expirada ou Cancelada fora do caminho). Nó feito: preenchido `action` com check. Atual: anel `action` de 2 px. Futuro: vazado `border`. Expirada ou cancelada: ícone `X` com `text-destructive`.
- Cada passo mostra o título (14/600), a data `dd/mm/aaaa hh:mm` (13 `muted`) e, no atual, a frase `nextStepText`.
- É uma lista ordenada (`<ol>`), com o passo atual marcado com `aria-current="step"`.

### 8.6 Indicador de pagamento ao vivo (Frente D)

- Pílula de 28 px de altura, `rounded-full`, `px-3`, com ícone de 16 px e o rótulo (`PaymentView.label`) em 13/500.
- Tons pelo `tone`: neutro (`eva-tone-neutral`, ícone relógio), alerta (`eva-tone-warning`, ícone relógio de alerta), sucesso (`eva-tone-success`, ícone check) e perigo (`eva-tone-danger`, ícone alerta).
- **Ao vivo:** em `waiting_payment`, um ponto de 8 px `action` à esquerda pulsa (opacidade 1 → 0,4, 1,6 s). Com movimento reduzido, o ponto fica fixo e aparece o texto "atualiza sozinho".
- A mudança de estado é anunciada com `role="status"` e `aria-live="polite"`.

## 9. O que não fazer

`GlassCard`, `eva-aurora` e qualquer blur ou gradiente nas telas do vendedor. Cor de produto em texto corrido ou fundo grande. Mais de um botão com a cor de ação por área visível. Rótulo em inglês. Ícone sem rótulo acessível. Modal empilhado sobre modal: use um passo dentro da mesma folha.
