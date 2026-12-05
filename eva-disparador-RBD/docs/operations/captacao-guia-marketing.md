# Guia do marketing: ligar as landing pages na Eva

Vocês já têm as páginas. Para o lead cair no CRM da Eva (com a campanha de origem) e a Eva chamar
no WhatsApp, cada página precisa de duas coisas: o formulário enviando para a Eva e o botão de
WhatsApp com o link da Eva. Detalhes técnicos: `docs/operations/captacao-leads-anuncios.md`.

## 1. Antes de começar (peça à Eva/diretoria)

- O **código da página** (ex.: `mobimedical-site`). Cada página ou grupo de páginas tem um.
- Que o **domínio** de cada página (ex.: `https://lp.mobimedical.com.br`) esteja liberado na Eva.
  Domínio não liberado = o formulário é recusado.

## 2. Formulário

Opção A, mais simples: cole o bloco de `docs/operations/captacao-formulario-site.html` onde o
formulário deve aparecer e troque `FONTE` pelo código da página. Ele já tem tudo: campos,
consentimento, proteção contra robô, UTM e botão de WhatsApp. Pode mudar cores e textos à vontade.

Opção B, com o formulário de vocês: envie um POST em JSON para

```
https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/lead-intake?source=<código da página>
```

| Campo                                                                                    | Obrigatório | O que é                                              |
| ---------------------------------------------------------------------------------------- | ----------- | ---------------------------------------------------- |
| `name`                                                                                   | sim         | nome                                                 |
| `phone`                                                                                  | sim         | celular com DDD (qualquer formato)                   |
| `email`                                                                                  | não         | e-mail                                               |
| `consent`                                                                                | sim         | `true` (caixa marcada)                               |
| `consent_text`                                                                           | sim         | o texto exato ao lado da caixa                       |
| `consent_at`                                                                             | sim         | data e hora do envio, ex. `new Date().toISOString()` |
| `submission_id`                                                                          | recomendado | um código único por formulário (evita duplicar)      |
| `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`, `utm_term`, `gclid`, `fbclid` | não         | copie da URL da página                               |
| `page_url`                                                                               | não         | endereço da página                                   |
| `website`                                                                                | —           | campo escondido e vazio (armadilha para robô)        |

Respostas: `{"ok":true}` deu certo. `{"ok":false,"error":"invalid_phone"}` (celular inválido),
`consent_required` (caixa não marcada), `rate_limited` (muitos envios seguidos), `intake_disabled`
(a Eva ainda está desligada).

Texto de consentimento sugerido: "Aceito que a MobiMedical entre em contato comigo pelo WhatsApp
e por e-mail sobre os planos de telemedicina, conforme a Política de Privacidade. Posso cancelar a
qualquer momento respondendo SAIR."

## 3. Botão de WhatsApp com UTM

Use este link (no botão, na bio, nos anúncios de clique para WhatsApp):

```
https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/lead-intake?source=<código>&wa=1&utm_source=<origem>&utm_medium=<mídia>&utm_campaign=<campanha>
```

Ele abre o WhatsApp da MobiMedical com a mensagem pronta e um código (ex.: `código EVA-7K2QPM`).
Peça para a pessoa não apagar o código: é ele que liga a conversa à campanha.

## 4. UTM: como nomear

- Meta pago: `utm_source=instagram` ou `facebook`, `utm_medium=paid_social`.
- Google pago: `utm_source=google`, `utm_medium=cpc` (o `gclid` automático também vale).
- Orgânico (bio, post): `utm_source=instagram`, `utm_medium=bio` ou `post`.
- `utm_campaign`: o nome da campanha, sem espaços (ex.: `mm-curitiba-outubro`). Ele vira o centro
  de custo da campanha na Eva, então use o mesmo nome no gerenciador de anúncios.

## 5. Meta Lead Ads (formulário dentro do anúncio)

Não precisa de página: a Eva recebe direto do Meta. A diretoria configura uma vez (webhook e
segredos). Para o marketing: use os campos padrão **nome completo, telefone e e-mail** e inclua
uma pergunta de consentimento "Aceito contato pelo WhatsApp" (caixa personalizada).

## 6. Como testar

1. Abra a página com `?utm_source=teste&utm_medium=teste&utm_campaign=teste-mkt`.
2. Envie o formulário com seu celular. A mensagem "Pronto! A Eva vai te chamar…" deve aparecer.
3. Peça para a Eva/diretoria conferir no CRM: o lead aparece com "Origem do contato" = campanha
   `teste-mkt`. Enviar de novo com o mesmo celular não cria outro lead.
4. Clique no botão de WhatsApp: abre o chat com o código. Envie a mensagem.
5. Se der `intake_disabled`, a Eva ainda não foi ligada; se o formulário não envia e o console
   do navegador mostra erro de CORS, o domínio não foi liberado.
