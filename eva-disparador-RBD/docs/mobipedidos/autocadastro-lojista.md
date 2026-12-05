# Autocadastro do lojista MobiPedidos

Trem `eva_trem_autocadastro_mp_20261109`, migration `20261115000000_eva_mobipedidos_self_signup.sql`.
Flags `eva.mobipedidos_self_signup` (global) e `eva.mobipedidos_self_signup_whatsapp` (por empresa), as duas desligadas.

## Fluxo (2ª leva: mesmo fluxo da EVA e WhatsApp validado)

Migration `20261115100000_eva_mobipedidos_signup_whatsapp_code.sql`. Flag nova: `eva.mobipedidos_self_signup_phone_code`, desligada. Sem ela o site fica fechado.

1. No site, o lojista informa o nome da loja, o CNPJ, o e-mail e o WhatsApp, todos obrigatórios. Não há senha no formulário. No chat são o nome, o CNPJ e o e-mail; o número é o da conversa.
2. `eva_mobipedidos_signup_reserve` reserva o CNPJ. São recusados: um cadastro vivo com o mesmo CNPJ, uma loja instalada (`pedidos.eva_installations`), o CNPJ na configuração de uma loja (`pedidos.store_settings.config.cnpj`; `pedidos.restaurants` não tem coluna de CNPJ) e uma assinatura viva.
3. No site, o código de 6 dígitos vai para o WhatsApp pelo chip de OTP da EVA, a mesma rota do cadastro do paciente (`private.eva_patient_self_registration_active_route`).
   - O banco guarda só o HMAC do código (`patientOtpDigest`, amarrado ao cadastro).
   - O código vale 10 minutos. São 5 tentativas por cadastro, e o reenvio não zera a contagem. Na 5ª o cadastro cai e o CNPJ fica livre.
   - São 3 envios por cadastro, com 60 s entre eles, e no máximo 6 códigos por número em 24 h (no banco e na Edge, no envio e no reenvio). Há também limites por IP, número, CNPJ e e-mail.
   - Sem o número validado em 30 minutos, o cadastro expira e o CNPJ fica livre.
   - O código conta como `otp` na cota do grupo de chips (`eva_chip_pool_outbox_kind`).
   - O gate transacional da EVA recusa número que nunca escreveu para a empresa. Por isso o código segue o caminho do OTP do paciente: chamada direta ao provedor, com a linha em `message_delivery_outbox` (`source = mobipedidos_signup_otp`).
4. Com o número validado (no chat, a conversa já prova o número), a conta nasce por **convite por e-mail**, como o convite de staff da EVA. Ninguém escolhe senha antes de provar o e-mail: a senha é criada pelo link (`/reset-password`).
5. A pessoa cria a senha e entra. O painel chama a ação `complete` com o JWT do usuário. A loja nasce só com o e-mail confirmado, o número validado e a marca do cadastro.
6. Com o número validado, se o e-mail não for confirmado em 48 h, ele expira e o CNPJ fica livre. A conta morta (nunca confirmada e nunca usada) é apagada na próxima tentativa com o mesmo e-mail.
7. Convite de supervisor da franquia (`eva_franquia_supervisor_convite_preparar`): conta com e-mail não confirmado não é vinculada, e o convite volta `indisponivel`. O vendedor que ainda não confirmou o e-mail precisa confirmar (pelo link do e-mail ou por "Esqueci minha senha") antes de a supervisora tentar de novo.

## Contestação de CNPJ

Quando alguém cadastra um CNPJ que não é seu, o dono verdadeiro recebe "não foi possível concluir o cadastro" e procura o suporte.

1. O suporte confere o documento da empresa (cartão CNPJ, contrato social ou certificado digital) e o vínculo de quem pede com ela.
2. Com o pedido conferido, a coordenação procura o cadastro em `private.eva_mobipedidos_signups` pelo CNPJ (só service_role) e vê o status:
   - `RESERVED` (não confirmado): marque `FAILED` com `error_code = 'contested'` pela função `eva_mobipedidos_signup_fail`. O CNPJ fica livre.
   - `PROVISIONED` (loja criada): suspenda a loja pelo provisionamento (`action: 'suspend'` ou `'revoke'`, sem apagar dados) e marque o cadastro como `FAILED` com `contested`. Mudar o status de um cadastro já provisionado é correção manual de dados: precisa de pedido do dono e passa por migration compensatória ou por script revisado. Nunca edite produção à mão.
3. O dono verdadeiro refaz o cadastro.
4. Registre o caso, com data e o documento conferido, no histórico do suporte.

## Pendências do dono antes de ligar

- `https://pedidos.yattatecnologia.com` em `EVA_ALLOWED_ORIGINS` (CORS da Edge).
- Redirect do Auth: `/reset-password` em `pedidos.yattatecnologia.com` (link do convite).
- Chip de OTP configurado (o mesmo do cadastro do paciente) e `EVA_PATIENT_OTP_PEPPER` nas Edges (sem ele, o HMAC usa a chave derivada da service role).
- Template de convite do Auth em português, com a marca MobiPedidos.
- SMTP próprio no Auth. O SMTP padrão do Supabase manda poucos e-mails por hora.
- Ligar `eva.mobipedidos_self_signup_phone_code` junto com `eva.mobipedidos_self_signup`.
- **CAPTCHA obrigatório:** sem provedor e segredo configurados, a Edge recusa o cadastro (503), com ou sem flag. Escolher o provedor (`turnstile` ou `hcaptcha`). Configurar `MOBIPEDIDOS_SIGNUP_CAPTCHA_PROVIDER` e `MOBIPEDIDOS_SIGNUP_CAPTCHA_SECRET` na Edge e `VITE_MOBIPEDIDOS_SIGNUP_CAPTCHA_PROVIDER` e `VITE_MOBIPEDIDOS_SIGNUP_CAPTCHA_SITE_KEY` no cardápio.
