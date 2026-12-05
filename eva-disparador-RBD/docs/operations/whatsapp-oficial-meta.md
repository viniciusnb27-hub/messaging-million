# WhatsApp oficial (Cloud API da Meta)

A Eva continua disparando pelos chips da UAZAPI, porque a API oficial custa caro para volume.
O número oficial fica pronto para **atendimento**, **código de acesso (OTP)** e **cobrança**. Ele
nunca entra no rodízio de disparo em massa.

Tudo começa **desligado** pela flag `eva.whatsapp_cloud`. Nada sai nem entra pelo número oficial
até o dono criar os segredos e ligar a flag na empresa.

## O que já está pronto na Eva

| Parte                       | Onde                                                                         |
| --------------------------- | ---------------------------------------------------------------------------- |
| Adaptador "meta_cloud"      | `supabase/functions/_shared/providers/whatsapp-meta-cloud.ts`                |
| Envio pelo mesmo contrato   | `whatsappProvider.ts`: `sendText`, `sendMedia`, `sendTemplate`, `markAsRead` |
| Webhook oficial             | Edge Function `whatsapp-cloud-webhook`                                       |
| Templates e status          | Edge Function `whatsapp-cloud-templates` e webhook                           |
| Número como dispositivo     | Tela **Plano de chips** (`/devices/plano`), cartão "WhatsApp oficial"        |
| Janela de 24 horas          | `eva_whatsapp_official_window`; a Meta também recusa (erro 131047)           |
| Custo estimado por conversa | `eva_whatsapp_official_costs` (painel de custos)                             |

A mensagem que chega pelo número oficial cai na **mesma conversa** do cliente na Eva. O cliente é
um só, em qualquer canal.

## Regras de envio

- **Dentro de 24 horas** da última mensagem do cliente no número oficial: texto livre, mídia e
  template.
- **Fora da janela**: só **template aprovado** pela Meta. Texto livre volta com o erro
  `janela_24h_fechada`.
- **Preço** (modelo por mensagem da Meta, Brasil, em dólar): marketing ≈ US$ 0,0625; utilidade e
  autenticação ≈ US$ 0,0068; atendimento dentro da janela = grátis. É estimativa para o painel.
  A fatura da Meta é a fonte da verdade. Os preços ficam em `private.eva_whatsapp_official_prices`.

## Passo a passo do dono

### 1. Conta comercial e WhatsApp Business Account (WABA)

1. Entre em <https://business.facebook.com> com a conta do Grupo Yatta e confira a empresa em
   **Configurações do negócio → Informações da empresa**. Faça a **verificação da empresa** (CNPJ e
   documento). Sem ela, o limite de envio fica baixo.
2. Em <https://developers.facebook.com>, clique em **Meus apps → Criar app**, tipo **Empresa**, e
   ligue o app à conta comercial do Grupo Yatta.
3. No app, adicione o produto **WhatsApp**. A Meta cria (ou pede para escolher) a **WhatsApp
   Business Account**.

### 2. Registrar o número

1. Em **WhatsApp → Configuração da API → Adicionar número de telefone**, informe o nome de exibição
   (ex.: "MobiMedical") e o número.
2. Use um número **que não esteja em uso no WhatsApp do celular** (nem no WhatsApp Business). Se
   estiver, apague a conta do WhatsApp nesse número antes.
3. Confirme o código por SMS ou ligação.
4. Anote dois números que aparecem na tela:
   - **Phone Number ID** (identificação do número de telefone);
   - **WhatsApp Business Account ID** (WABA ID).

### 3. System User com token permanente

1. Em **Configurações do negócio → Usuários → Usuários do sistema**, clique em **Adicionar**.
   Nome: `eva-whatsapp`. Função: **Admin**.
2. Em **Atribuir ativos**, dê ao usuário o **app** (controle total) e a **conta do WhatsApp**
   (controle total).
3. Clique em **Gerar novo token**, escolha o app e marque só estas permissões:
   - `whatsapp_business_messaging`
   - `whatsapp_business_management`
4. Validade: **Nunca**. Copie o token na hora (ele não aparece de novo).

### 4. Segredos que o dono cria

No Supabase, em **Edge Functions → Secrets** do projeto de produção, crie:

| Segredo                       | O que é                                                                                             |
| ----------------------------- | --------------------------------------------------------------------------------------------------- |
| `WHATSAPP_CLOUD_ACCESS_TOKEN` | O token do System User (passo 3).                                                                   |
| `WHATSAPP_CLOUD_APP_SECRET`   | **Chave secreta do app** (Configurações do app → Básico). Confere a assinatura X-Hub-Signature-256. |
| `WHATSAPP_CLOUD_VERIFY_TOKEN` | Uma senha longa inventada por você (ex.: 32 letras e números). Vai também no passo 5.               |

Opcional: `WHATSAPP_CLOUD_GRAPH_VERSION` (padrão `v23.0`) para trocar a versão da API.

Se o worker da fila (`eva-queue`) for responder pelo número oficial, o mesmo
`WHATSAPP_CLOUD_ACCESS_TOKEN` precisa estar no ambiente dele na VPS.

Nunca cole esses valores em conversa, PR ou planilha.

### 5. Webhook na Meta

1. No app, em **WhatsApp → Configuração → Webhook**, clique em **Editar**.
2. **URL de retorno**: `https://<projeto>.supabase.co/functions/v1/whatsapp-cloud-webhook`.
3. **Token de verificação**: o mesmo valor de `WHATSAPP_CLOUD_VERIFY_TOKEN`.
4. Em **Campos do webhook**, assine `messages` e `message_template_status_update`.

A Edge Function só funciona depois de publicada pelo trem de release. A coordenadora publica.

### 6. Cadastrar o número na Eva

1. Abra **Plano de chips** (`/devices/plano`) como dono C-Level.
2. No cartão **WhatsApp oficial**, preencha nome, telefone, **Phone Number ID**, **WABA ID**,
   produto (ex.: `MOBIMEDICAL`) e o motivo.
3. Marque para que ele serve: **Atendimento**, **Código de acesso (OTP)** e/ou **Cobrança**.
   Disparo em massa não é opção.

### 7. Templates

1. Crie os templates no **WhatsApp Manager → Modelos de mensagem** (ex.: `cobranca_vencida` em
   Utilidade, `codigo_acesso` em Autenticação). Use variáveis `{{1}}`, `{{2}}`.
2. Na Eva, clique em **Atualizar da Meta**. A lista mostra o status: Aprovado, Em análise,
   Recusado (com o motivo), Pausado.
3. Depois disso o webhook mantém o status atualizado sozinho.

### 8. Ligar

A flag `eva.whatsapp_cloud` liga **por empresa**, só com a decisão do dono. Antes de ligar,
confira os segredos (passo 4) e o webhook (passo 5).

## O que fica para depois (não está neste PR)

- O OTP do portal e a régua de cobrança ainda saem pelos chips. Apontar esses fluxos para o número
  oficial (com o template de autenticação ou de utilidade) é uma decisão do dono, por flag.
- Baixar mídia recebida pelo número oficial (a Meta exige o token para baixar). Hoje a mensagem
  entra como "[imagem recebido]" com a legenda.
