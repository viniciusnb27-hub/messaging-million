# Google Ads na Eva: passo a passo da conexão

Tudo nasce **desligado**. Nada é lido nem mudado no Google até o dono criar o acesso, guardar os segredos e ligar as flags. Quem cria os valores é o dono; este documento só usa os **nomes**. Nunca cole um token em chat, e-mail ou no repositório.

## O que a Eva passa a fazer (com as flags ligadas)

1. **Ler** a cada rodada: por campanha e por dia, gasto, cliques, impressões, conversões e orçamento diário do Google; e o `gclid` dos cliques.
2. **Entregar o gasto ao ROI** (#809): a Edge chama `eva_ads_spend_ingest` com a fonte `google_api`. O ROI, o CPL, o CAC e o ROAS são calculados lá (Retorno por campanha); o Google Ads daqui **não calcula retorno** nem devolve conversão offline ao Google (frente Conversões).
3. **Controlar** (opcional, flag separada): pausar, ativar e mudar o orçamento diário. Todo pedido passa pela **confirmação da Diretoria**, fica registrado (quem pediu, quem confirmou, motivo, resultado) e respeita limites.
4. **Sugerir**, em português, só com o que o Google informa (custo por clique e por conversão). O retorno em vendas se confirma no ROI.

Onde ver: Comercial → Aquisição (cartão Google Ads). Para o ROI casar gasto e lead, use `utm_campaign={campaignid}` nos anúncios: a chave do gasto é o id da campanha.

## Parte A: criar o acesso (você, no navegador)

### 1. Conta de administrador (MCC)

1. Entre em <https://ads.google.com/home/tools/manager-accounts/> com o e-mail do Grupo Yatta e crie uma **conta de administrador (MCC)**.
2. Dentro do MCC, vincule a conta de anúncios da MobiMedical (ou crie uma nova). Anote:
   - **ID da conta de anúncios** (10 dígitos, ex.: 123-456-7890) → é o `customer_id`.
   - **ID do MCC** (10 dígitos) → é o `GOOGLE_ADS_LOGIN_CUSTOMER_ID`.

### 2. Developer token

1. No MCC: **Administrador → Centro de API** (Admin → API Center).
2. Preencha o formulário de acesso à API (nome da empresa, e-mail de contato, uso: "ler relatórios e gerenciar nossas próprias campanhas").
3. Copie o **developer token**. Ele começa com acesso de **teste** (só contas de teste). Peça o **Acesso básico** (Basic access) no mesmo formulário; a aprovação do Google leva alguns dias úteis. Sem ele, a leitura de contas reais falha com erro de permissão.
4. Guarde como `GOOGLE_ADS_DEVELOPER_TOKEN`.

### 3. OAuth (client id, client secret e refresh token)

1. Em <https://console.cloud.google.com/> crie um projeto (ex.: "Eva Google Ads") e **ative a "Google Ads API"** em APIs e serviços → Biblioteca.
2. **Tela de consentimento OAuth**: tipo _Externo_ (ou _Interno_, se tiver Workspace), nome "Eva". Adicione o escopo `https://www.googleapis.com/auth/adwords`. Adicione o seu e-mail como usuário de teste e **publique o app em "Produção"**; em modo de teste o refresh token expira em 7 dias.
3. **Credenciais → Criar credenciais → ID do cliente OAuth** → tipo _Aplicativo da Web_. Em "URIs de redirecionamento autorizados" coloque `https://developers.google.com/oauthplayground`. Copie:
   - **ID do cliente** → `GOOGLE_ADS_CLIENT_ID`
   - **Chave secreta do cliente** → `GOOGLE_ADS_CLIENT_SECRET`
4. Gere o **refresh token** (uma vez) em <https://developers.google.com/oauthplayground>:
   - engrenagem → marque _Use your own OAuth credentials_ e cole o ID e a chave do passo 3;
   - em "Step 1" digite o escopo `https://www.googleapis.com/auth/adwords` → _Authorize APIs_ → entre com um usuário que tenha acesso ao MCC;
   - _Exchange authorization code for tokens_ → copie o **Refresh token** → `GOOGLE_ADS_REFRESH_TOKEN`.
5. O usuário que autorizou precisa ter permissão **Padrão** ou **Administrador** na conta (para pausar/ativar/mudar orçamento). Só para leitura, "Somente leitura" basta.

## Parte B: guardar os segredos (quem opera o servidor)

Crie como **Function secrets** do Supabase (nunca no repositório, nunca no banco), só estes nomes:

| Nome                           | O que é                                                                                                                                                                                         |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GOOGLE_ADS_DEVELOPER_TOKEN`   | developer token do Centro de API                                                                                                                                                                |
| `GOOGLE_ADS_CLIENT_ID`         | ID do cliente OAuth                                                                                                                                                                             |
| `GOOGLE_ADS_CLIENT_SECRET`     | chave secreta do cliente OAuth                                                                                                                                                                  |
| `GOOGLE_ADS_REFRESH_TOKEN`     | refresh token gerado no passo A.3                                                                                                                                                               |
| `GOOGLE_ADS_LOGIN_CUSTOMER_ID` | (opcional) ID do MCC, só dígitos                                                                                                                                                                |
| `GOOGLE_ADS_API_VERSION`       | (opcional) ex.: `v23`. Se vazio, a Eva usa o padrão do código. O Google aposenta versões antigas: confira a versão vigente em <https://developers.google.com/google-ads/api/docs/release-notes> |

Os mesmos nomes `GOOGLE_ADS_*` são usados pela importação de gasto do ROI (#809). Com a Edge do Google Ads ligada, ela entrega o gasto ao ROI (mesma chave, sem contar duas vezes); desligue o Google na importação do ROI para não haver duas leituras.

## Parte C: ligar (só com o dono pedindo)

1. **Leitura**: flag `eva.google_ads_sync` ligada para a empresa, com `customer_id` (só dígitos) na configuração da flag e, se usar MCC, `login_customer_id`. `days_back` padrão 3 (máximo 30; os cliques/gclid só olham os 3 dias mais recentes por chamada).
2. **Rodar**: a Edge `eva-google-ads-sync` roda por agendador (header `x-eva-internal-secret`). O agendador é criado pelo dono/operação, não por esta entrega; sem ele, nada roda sozinho.
3. **Controles** (depois de a leitura estar boa): flag `eva.google_ads_controls`. Os limites ficam na configuração da flag:
   - `max_budget_change_pct` (padrão 30): variação máxima do orçamento diário por pedido;
   - `max_daily_budget_cents` (padrão 50000 = R$ 500/dia): teto por campanha;
   - `max_changes_per_day` (padrão 10): mudanças aplicadas por dia.
4. **Rastreio na landing page**: ative a **marcação automática** (auto-tagging) na conta, para o `gclid` ir na URL; e use no modelo de rastreamento `?utm_source=google&utm_medium=cpc&utm_campaign={campaignid}`. A captação grava `gclid` e UTM no lead; o ROI usa o `utm_campaign` para ligar lead e gasto.

## Como funciona um controle

1. Gestor da empresa escolhe a campanha, a ação e escreve o **motivo** → pedido _pendente_ (limites já conferidos).
2. **Diretoria** confirma (ou recusa) na própria tela.
3. Na próxima rodada da Edge, o pedido é conferido de novo contra o orçamento atual e aplicado no Google (pedido confirmado vale por 24 h). Fica _aplicado_ ou _falhou_ com o código do erro.

Toda mudança no Google fica em `eva_google_ads_change_requests`; nada muda sem esse registro.

## Se algo falhar

| Código                                                                      | Significado                                                                                 |
| --------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `google_ads_secrets_missing`                                                | falta algum dos 4 segredos obrigatórios                                                     |
| `google_ads_refresh_token_invalid`                                          | refresh token revogado ou expirado: gere outro (A.3), e confira se o app está em "Produção" |
| `google_ads_forbidden`                                                      | o usuário do token não tem acesso à conta, ou o developer token ainda é de teste            |
| `google_ads_rate_limited`                                                   | limite do Google: a próxima rodada tenta de novo                                            |
| `google_ads_budget_change_too_large` / `_above_cap` / `_daily_change_limit` | o pedido passou dos limites; peça um valor menor ou ajuste a flag                           |
