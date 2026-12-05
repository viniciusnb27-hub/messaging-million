# Meta Ads na Eva (Facebook e Instagram)

Passo a passo para o Ederson e o Michael ligarem as campanhas do Facebook e do Instagram à
Eva. Com isso, a Eva lê o resultado de cada campanha, junta com as vendas e permite pausar,
ativar ou mudar o orçamento sem abrir o Gerenciador de Anúncios.

Tudo começa **desligado** (chave `eva.meta_ads`). Nada muda na Meta sem a confirmação da
Diretoria.

## O que a Eva faz

- **Lê** campanhas, conjuntos e anúncios: gasto, impressões, cliques, CTR, CPC, leads e
  conversões. As conversões incluem as enviadas pela Conversions API (frente "Conversões").
  A leitura roda uma vez por dia e também pelo botão "Atualizar agora".
- **Junta com as vendas da Eva.** Para cada campanha, mostra leads, vendas, receita, CPL,
  CAC e ROAS. Usa o mesmo cálculo do "Retorno por campanha", então os números batem com
  o Cockpit e o BI.
- **Controla:** pausar, ativar e mudar o orçamento diário. Sempre em dois passos (pedir e
  confirmar), só pela Diretoria e dentro do limite máximo configurado. Cada mudança grava
  quem pediu, quem confirmou, o valor de antes, o de depois e a resposta da Meta.
- **Sugere**, em português, por exemplo: "A campanha X traz venda a R$ 60 por cliente e
  cada cliente deve render R$ 478: vale aumentar o orçamento de R$ 50 para R$ 60 por dia."
  As sugestões são só sugestões: o dono aprova cada uma, e a confirmação continua valendo.

Onde fica: **Comercial → Aquisição**, cartão "Campanhas Meta (Facebook e Instagram)".

## Passo 1 — Conferir o Business Manager

Em [business.facebook.com](https://business.facebook.com) → **Configurações do negócio**:

1. Em **Contas → Contas de anúncios**, a conta de anúncios da MobiMedical deve aparecer e
   estar em **reais (BRL)**.
2. Em **Contas → Páginas**, a página do Facebook deve aparecer.
3. Em **Contas → Contas do Instagram**, a conta do Instagram deve estar ligada à página.

## Passo 2 — Criar o app

1. Entre em [developers.facebook.com](https://developers.facebook.com) → **Meus apps** →
   **Criar app**.
2. Escolha o tipo **Empresa** e ligue o app ao Business Manager do Grupo Yatta.
3. No painel do app, adicione o produto **Marketing API**.
4. Em **Configurações do app → Básico**, guarde a **Chave secreta do app**. Ela vira o
   segredo `META_ADS_APP_SECRET` no passo 5.

O acesso padrão basta, porque a Eva só mexe nas contas do próprio negócio.

## Passo 3 — Criar o System User ("usuário do sistema")

1. Em **Configurações do negócio → Usuários → Usuários do sistema**, clique em
   **Adicionar**.
2. Dê o nome **Eva** e escolha a função **Funcionário**.
3. Clique em **Atribuir ativos** e dê ao usuário Eva:
   - **Conta de anúncios:** "Gerenciar campanhas" (é o que permite pausar e mudar
     orçamento) e "Ver desempenho".
   - **Página:** acesso para ver o desempenho e os leads.
   - **Conta do Instagram:** acesso de leitura.
   - **App:** o app criado no passo 2.

## Passo 4 — Gerar o token

1. Ainda em **Usuários do sistema → Eva**, clique em **Gerar novo token**.
2. Escolha o app do passo 2 e a validade **Nunca expira**.
3. Marque as permissões:
   - `ads_read`: ler campanhas e resultados;
   - `ads_management`: pausar, ativar e mudar orçamento;
   - `leads_retrieval`: ler os leads dos formulários da Meta;
   - `pages_read_engagement`: ler a página;
   - `pages_show_list` e `instagram_basic`: listar as páginas e a conta do Instagram na
     conexão.
4. Copie o token **uma vez só**. Ele vai direto para o segredo do passo 5. Não mande o
   token por WhatsApp, e-mail ou chat.

## Passo 5 — Criar os segredos

Quem cria os segredos é o dono, ou o Michael com a autorização dele, no Supabase do projeto
de produção: **Edge Functions → Secrets**. O código só conhece os nomes:

| Segredo                 | Obrigatório | O que é                                                            |
| ----------------------- | ----------- | ------------------------------------------------------------------ |
| `META_ADS_ACCESS_TOKEN` | sim         | Token do usuário do sistema Eva (passo 4).                         |
| `META_ADS_APP_SECRET`   | recomendado | Chave secreta do app (passo 2). A Eva assina cada chamada com ela. |
| `META_GRAPH_VERSION`    | não         | Versão da API da Meta. O padrão é `v23.0`.                         |

O "Retorno por campanha" (#809) usa o mesmo `META_ADS_ACCESS_TOKEN`. Não crie um segundo
token.

Depois de criar o `META_ADS_APP_SECRET`, ligue **Exigir prova de segredo do app** em
Configurações do app → Avançado.

## Passo 6 — Parâmetros de URL nos anúncios (é isso que liga venda à campanha)

Em cada anúncio, abra o Gerenciador e vá em **Rastreamento → Parâmetros de URL**. Cole:

```
utm_source={{site_source_name}}&utm_medium=paid_social&utm_campaign={{campaign.id}}&utm_content={{ad.id}}&utm_term={{adset.id}}&utm_id={{campaign.id}}
```

- `utm_campaign={{campaign.id}}` é o elo entre a venda e a campanha. Com o id, nada se
  perde quando a campanha muda de nome. Com o nome, só funciona se o nome for único.
- O `fbclid` (que a Meta põe sozinha) é gravado pela captação e usado pela Conversions API.
  O `fbclid` sozinho não diz a campanha. Leads sem UTM aparecem como "Meta sem campanha
  identificada", e a Eva avisa.

## Passo 7 — Ligar (pedir à coordenação)

1. Publicar o trem que leva esta integração (a coordenação monta), com a autorização do dono.
2. Ligar a chave `eva.meta_ads` para a empresa MobiMedical.
3. Na Eva, em **Comercial → Aquisição**, clicar em **Conectar conta da Meta**. A Eva lista
   as contas de anúncio, as páginas e o Instagram.
4. Em **Limites de orçamento**, definir:
   - o máximo por campanha por dia (o padrão é R$ 200);
   - o aumento máximo de uma vez (o padrão é 50%).
5. Leitura diária automática: `EVA_META_ADS_SYNC_ENABLED=true` no agendador. Opcional:
   `EVA_META_ADS_SYNC_INTERVAL_MS`, com o padrão de 24 h e o mínimo de 1 h.

## Como usar no dia a dia

1. Escolha o período (7, 30 ou 90 dias) e leia cada campanha: gasto, leads, vendas e quanto
   custou cada cliente (CAC).
2. Leia as **Sugestões da Eva**. Se concordar, clique em **Aprovar**.
3. A Eva mostra "de → para". Clique em **Confirmar** para aplicar na Meta, ou em
   **Cancelar**.
4. O pedido vale por 30 minutos. Depois disso, peça de novo.
5. O **Histórico de mudanças** mostra tudo o que foi feito e se a Meta confirmou.

## Siglas

- **CTR**: cliques ÷ impressões. Mostra quanto o anúncio chama atenção.
- **CPC**: gasto ÷ cliques.
- **CPL**: gasto ÷ leads da Eva. É o custo de cada contato.
- **CAC**: (gasto + custo de IA) ÷ vendas. É o custo de cada cliente.
- **ROAS**: receita ÷ gasto. O valor 2x quer dizer que cada R$ 1 voltou R$ 2. Em
  assinatura, o primeiro mês sozinho costuma dar ROAS baixo.
- **LTV estimado**: mensalidade média × meses de fidelidade. A Eva sugere aumentar quando o
  LTV é pelo menos 3 vezes o CAC.

## Segurança

- O token fica só no segredo do servidor. A tela nunca o vê.
- Para revogar: **Usuários do sistema → Eva → Revogar tokens**. Se o token vazar, revogue,
  gere outro e atualize o `META_ADS_ACCESS_TOKEN`.
- Pausar, ativar e mudar orçamento: só a Diretoria, dentro do limite, com registro de quem
  fez.
