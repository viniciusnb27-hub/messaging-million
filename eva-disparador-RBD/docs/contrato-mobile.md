# Contrato do app MobiMedical com a EVA — BFF mobile

> **CONGELADO v1 — 2026-11-03 (horário de Brasília).** Já inclui a mudança do dono: o cadastro cria a conta antes do OTP (`pending_verification`) e o OTP vira a validação logo depois.
> Fonte: código real do `eva-disparador` (`src/lib/patient-auth-server.ts`, `src/lib/patient-mobile-server.ts`, `src/lib/eva/clinic-client.ts`, `src/lib/patient-plan-client.ts`, `supabase/functions/*`, `supabase/migrations/*`).
> Mudança neste contrato = nova versão (v1.1, v2…) marcada aqui no topo. O app copia os schemas Zod da seção 9 para `src/api/schemas.ts`.

## 1. Base, cabeçalhos e versão

- Base: `https://app.mobimedical.com.br/api/patient-mobile` (homologação: `https://paciente-homolog.yattatecnologia.com/api/patient-mobile`). Só HTTPS. Variável do app: `EXPO_PUBLIC_API_URL` = o host, sem caminho.
- Todo pedido leva:
  - `X-App-Version`: semver `MAJOR.MINOR.PATCH` (ex.: `1.0.0`).
  - `X-App-Variant`: `mobimedical` (fase 2: o id do sabor, liberado pela env `EVA_PATIENT_MOBILE_VARIANTS`).
  - `X-Device-Id`: UUID v4 em minúsculas, gerado uma vez na instalação e guardado no SecureStore.
  - `Content-Type: application/json` em todo POST (corpo ≤ 16 KB, objeto JSON).
  - `Authorization: Bearer <accessToken>` quando houver token.
- Proibido mandar `Origin` ou `Sec-Fetch-*` (o servidor responde `403 client_denied`; navegador nunca usa esta API). Sem cookies.
- Métodos: `GET` só em `/session` e `/legal/current`; o resto é `POST`. Outro método: `405 method_not_allowed`. Rota fora da lista: `404 not_found`.
- Respostas: sempre JSON, `Cache-Control: no-store`. Erro = `{ "error": "<codigo>" }` (às vezes com campos extras listados aqui).
- Versão mínima: abaixo de `EVA_PATIENT_MOBILE_MIN_VERSION` (padrão `1.0.0`) → `426 { error: "app_update_required", minVersion: "x.y.z" }`. O app mostra "Atualize o app" com link da loja e não tenta de novo.
- Cabeçalho ausente ou inválido (versão, sabor, device): `400 invalid_client`.
- Flag desligada (`EVA_PATIENT_MOBILE_AUTH_ENABLED` ≠ `true`, padrão): `GET /session` → `200 { enabled: false, state: "anonymous" }`; todo o resto → `404 not_found`. O app mostra "Em breve".

## 2. Autenticação

- Dois tokens opacos, guardados só no SecureStore, nunca em log:
  - `accessToken` = `mat_` + 43 caracteres base64url. Vale **15 minutos** (`accessExpiresIn` = 900).
  - `refreshToken` = `mrt_` + 43 caracteres. Vale 1 h (login/cadastro em andamento), 7 dias (`pending_verification`) ou 30 dias (sessão do paciente), deslizante a cada refresh.
- Os tokens são amarrados ao `X-Device-Id`: o mesmo token com outro device é inválido.
- O JWT do Supabase, o token de confiança do aparelho e o PIN nunca saem do servidor.
- **Emissão:** qualquer resposta (sucesso ou erro) pode trazer `tokens: MobileTokens`. Sempre que vier, o app **substitui** os dois tokens guardados, antes de qualquer outra coisa. Vem quando:
  - o primeiro passo de um fluxo cria a sessão (ex.: `otp/request`, `registration/complete`, `pin/login`);
  - o nível muda (entrou, conta confirmada, PIN trocado): os tokens antigos deixam de valer.
- **Refresh com rotação:** `POST /refresh { refreshToken }` devolve um par novo; o refresh usado morre.
  - Reapresentar um refresh já usado = **reuso** → a sessão inteira é revogada (`401 session_revoked`) e a sessão nativa encerrada. Por isso o app faz **um refresh por vez** (fila/mutex) e só grava depois da resposta.
  - Resposta perdida no meio do refresh também cai em reuso: o paciente entra de novo com CPF + PIN. É o preço da detecção.
- **Quando renovar:** `401 access_token_expired` ou `401 access_token_invalid` → um `/refresh` e repete o pedido uma vez. Refresh com `401 session_revoked` → apaga os tokens e vai para "Entrar".
- `401 authentication_required` (fora do `/refresh`) = a sessão do paciente acabou no servidor (logout em outro lugar, PIN trocado, sessão nativa vencida): apaga os tokens e vai para "Entrar".
- `423 session_locked` (`{ error, pinConfigured }`) = trava de 15 min da sessão, em qualquer rota autenticada. **Mantém os tokens**, pede o PIN (`pin/login`) e repete o pedido.
- **Revogação:** `logout` revoga esta sessão; troca de PIN revoga todas as outras sessões do app da conta (e as do portal web); reuso de refresh revoga a sessão.
- **Rate limit** (janela de 10 min; `429 mobile_rate_limited`): por rota + CPF + `device_id` 10, por `device_id` 30, por IP 120 nas rotas de credencial (`otp/request`, `otp/verify`, `pin`, `pin/login`, `registration/complete`); no `pin/login` o balde de CPF só conta PIN errado. `refresh`: 600 por IP e 60 por device. `pin/login` com sessão ativa (destrave): 600 por IP no lugar de 120. Os limites do banco do portal (CPF, IP, navegador, bloqueio do PIN) continuam valendo por baixo (`429 pin_locked`, `429 pin_rate_limited`, `429 phone_rate_limited`, `429 company_lookup_limited`).

## 3. Estados da sessão

`state` em `/session` e nas respostas de login:

| state                  | quando                                            | o token abre                                                                                                                                |
| ---------------------- | ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `anonymous`            | sem token, ou sessão sem paciente                 | rotas públicas                                                                                                                              |
| `pending_verification` | conta criada no app, celular ainda não confirmado | só `session`, `otp/request`, `otp/verify`, `privacy/accept`, `terms/accept`, `legal/current`, `account/delete-request`, `logout`, `refresh` |
| `authenticated`        | paciente dentro                                   | tudo                                                                                                                                        |
| `locked`               | sessão travada (PIN pedido de novo)               | `pin/login`, `session`, `logout`                                                                                                            |
| `phone_required`       | conta antiga sem celular                          | `phone/request`, `phone/verify`, `session`, `logout`                                                                                        |

Com `pending_verification`, qualquer outra rota (proxy de PA, especialista, pagamento, histórico, `pin`, `pin/login`, `push/register`) → `403 verification_required`. Conta pendente não confirmada expira em `EVA_PATIENT_MOBILE_PENDING_DAYS` (padrão 7) dias e é limpa.

## 4. Rotas

Notação: `→ status corpo`. "Público" = sem `Authorization` (se houver token, ele é usado e precisa ser válido).

### `GET /session` (público)

→ `200 SessionResponse`. Sem token: `{ enabled: true, state: "anonymous" }`. Com token, `anonymous` = a sessão acabou e foi revogada aqui: apaga os tokens.

### `POST /refresh` (público) `{ refreshToken }`

→ `200 { ok: true, tokens }` · `401 session_revoked` · `429 mobile_rate_limited`.

### `POST /logout` `{}`

→ `200 { ok: true }` sempre (sem token também), inclusive com o `access` vencido do mesmo aparelho: mande o último `access` sem renovar antes. O app apaga os tokens.

### Login com CPF + PIN — `POST /pin/login` (público) `{ cpf: "11 dígitos", pin: "4 dígitos" }`

→ `200 SessionResponse` (`state: "authenticated"`, `pinConfigured: true`) + `tokens`.
Erros: `400 invalid_request` · `400 pin_invalid` (PIN errado, CPF sem conta ou conta inelegível: mesma resposta) · `429 pin_locked` (PIN pausado: leve ao fluxo de código, `otp/request` → `otp/verify`, que tira a pausa; aparelho com sessão viva do CPF só pausa pelas próprias falhas) · `429 pin_rate_limited` · `403 verification_required` · `503 patient_auth_unavailable`.

### Código por WhatsApp (entrar com código / esqueci meu PIN)

- `POST /otp/request` (público) `{ identifier: "CPF 11 dígitos" }` → `202 { ok: true, message }` + `tokens` (sessão de fluxo). Resposta igual exista ou não a conta.
- `POST /otp/verify` (com o token do passo anterior) `{ code: "6 dígitos", cpf }` → `200 SessionResponse` + `tokens` novos. `pinConfigured: false` → tela "Crie seu PIN" (`POST /pin`).
  Erros: `400 otp_invalid` (código errado/vencido/sem pedido) · `400 invalid_request` · `429 …`.
- Esqueci o PIN = `otp/request` → `otp/verify` → `POST /pin`.

### `POST /pin` (authenticated) `{ pin, confirmation }`

Cria ou troca o PIN; exige código do WhatsApp confirmado neste aparelho nos últimos 10 min.
→ `200 SessionResponse` + `tokens` novos; as outras sessões da conta caem.
Erros: `400 invalid_request` · `400 pin_too_simple` · `400 pin_otp_required` (sem código recente: mantém os tokens e pede o código) · `401 authentication_required` (a sessão caiu) · `503 patient_auth_unavailable`.

### Cadastro (conta antes do OTP)

1. `POST /registration/start` (público) `{ fullName, cpf, phone }` — só confere os campos, sem efeito. → `200 { ok: true }` · `400 registration_name_invalid | registration_cpf_invalid | registration_phone_invalid | registration_phone_landline`. Use a cada passo do wizard.
2. `POST /registration/complete` (público) `RegistrationCompleteRequest` (nome, CPF, celular, PIN + confirmação, aceite de privacidade e termos com versão e hash de `/legal/current`, empresa opcional) → `202 { enabled: true, state: "pending_verification", pinConfigured: false, phoneTail? }` + `tokens`. O código de 6 dígitos já sai pelo WhatsApp. `phoneTail` (2 dígitos) aparece quando o CPF já tem conta com outro número: o código foi para o número cadastrado ("enviamos para o número terminado em 12").
   Erros: os 4 do passo 1 · `400 invalid_request` · `400 pin_too_simple` · `409 policy_version_changed` · `409 terms_version_changed` (releia `/legal/current`) · `409 already_authenticated` · `429 mobile_rate_limited` · `503 patient_auth_unavailable`.
3. `POST /otp/request` `{}` (pending) → `202 { ok: true }`: reenvia o código (respeite 60 s entre reenvios na tela).
4. `POST /otp/verify` `{ code }` (pending) → `200 SessionResponse & { completed: true, existingAccount?: true, setup: { pin, privacy, terms } }` + `tokens` novos.
   - `setup.*` `false` = o passo não gravou; o app cai no gate correspondente (criar PIN, aceitar política/termos).
   - `existingAccount: true` = o código provou uma conta que já existia; o app entra nela e **não** troca PIN nem aceites.
   - `state: "phone_required"` (com `completed: true`, `existingAccount: true`, sem `setup`) = conta antiga sem celular: a pendência acabou, os `tokens` novos valem e o app vai para `phone/request`.
     Erros: `400 otp_invalid` · `409 registration_conflict` (CPF já confirmado em outra conta; resposta neutra, a conta pendente some, o app manda "Entrar") · `503 patient_auth_unavailable`.

### `POST /company/lookup` (público) `{ cnpj: "14 dígitos" }`

→ `200 { reference: CompanyReference }` (formato de `lookupPatientCompanyReference`, tratar como `unknown` validado: `{ cnpj, name?, … }`) · `400 invalid_request` · `429 company_lookup_limited` · `503 company_lookup_unavailable`.

### Política e termos

- `GET /legal/current` (público) → `200 { privacy: LegalDocument, terms: LegalDocument }`. É exatamente o par que o aceite exige (versão do servidor).
- `POST /privacy/accept` e `POST /terms/accept` `{ versionId, contentSha256, accepted: true }`
  - authenticated → `200 { accepted: true, versionId, contentSha256, acceptedAt }`.
  - pending → `200 { …, acceptedAt: null, pending: true }` (gravado ao confirmar a conta).
  - Erros: `409 policy_version_changed` / `409 terms_version_changed` · `403 operation_denied` · `401 authentication_required` · `400 <codigo de negócio>`.
- Status atual: proxy RPC `eva_patient_privacy_policy_status` / `eva_patient_terms_status` (`{}` → `{ accepted, versionId, contentSha256, … }`).

### `POST /account/delete-request` `{ confirmed: true, reason?: string ≤ 500 }`

- pending → `200 { status: "deleted" }`: apaga o usuário provisório e a reserva do cadastro; tokens morrem. `409 registration_conflict`: o cadastro já virou conta de verdade, nada foi apagado e os tokens morrem; o app manda "Entrar" e o pedido é feito logado. `503 patient_auth_unavailable`: nada foi apagado, os tokens valem e o app pode repetir.
- authenticated → `200 { data: AccountDeleteResult }` (RPC `eva_patient_account_delete_request(p_reason text)` da F2, ligada a `submit_privacy_request('erasure')`). O pedido nunca é recusado por dívida. O app mostra `retentionNotice`, que já traz o valor quando há débito.
- Campo novo `data.resolution` (opcional, aditivo; v1 pode ignorar, `status` continua `RECEIVED | ALREADY_OPEN`): `{ state, debt, chargeDelivery }`. Com a flag `eva.patient_erasure_auto` desligada, o pedido só é registrado: nunca vem `COMPLETED` e nada é anonimizado, cobrado ou enviado.
  - `state: "COMPLETED"` (só com a flag ligada): conta excluída, sessões e tokens mortos, push apagado. Sem `tokens` na resposta; o app limpa os tokens e vai para "Entrar". Um app v1 cai no próximo `401`.
  - `state: "PENDING_DEBT"`: `debt: { amountCents, projectedFineCents }` (`amountCents` já inclui a multa prevista). Conta e tokens seguem válidos. `chargeDelivery`: `"WHATSAPP_QUEUED"` (cobrança na fila; não garante entrega) ou `"NOT_SENT"` (flag `eva.patient_erasure_auto` desligada ou sem parcela a avisar).
  - `state: "PENDING_REVIEW"`: sem valor a mostrar (flag desligada sem débito, plano ativo sem débito, retenção legal ou falha interna). Conta e tokens seguem válidos; a equipe trata.
  - Repetir o pedido é seguro: devolve `ALREADY_OPEN` e reavalia, então conclui se o débito já foi pago.
- Erros: `400 invalid_request` · `401 authentication_required` · `400/403 <codigo patient_*>`.

### `POST /push/register` (authenticated) `{ platform: "ios" | "android", pushToken: string 16..512 }`

→ `200 { data: PushRegisterResult }` (RPC `eva_patient_push_device_register(p_device_hash, p_platform, p_push_token, p_app_version, p_app_variant)` da F2; `p_device_hash` é calculado no servidor). v1 só registra; envio desligado (`eva.patient_push_send`).

### Conta antiga sem celular (`phone_required`)

- `POST /phone/request { phone }` → `202 { ok: true }` · `400 phone_invalid | phone_landline` · `409 phone_in_use` · `429 phone_rate_limited`.
- `POST /phone/verify { code }` → `200 SessionResponse` · `400 otp_invalid` (mantém os tokens).

### `POST /proxy` (authenticated) `{ kind: "rpc" | "function", name, args? }`

Mesma allowlist do portal web (37 RPCs `eva_patient_*`/`eva_clinic_*`/`eva_client_*` e 4 funções). Fora dela: `403 operation_denied`.
→ `200 { data: <JSON da RPC/função> }`.
Erros: `401 authentication_required` · `403 operation_denied | <codigo>` · `400 <codigo>` · `403 verification_required` (pending).
O `<codigo>` só cruza se casar `^(patient|sales|clinic|postpaid)_[a-z0-9_]{3,80}$`; o resto vira `patient_operation_failed`.

## 5. Payloads do proxy usados pelo app

Escopo primeiro: `eva_clinic_patient_self_context` → `{ contexts: [{ empresaId, productId, beneficiaryClientId }] }` (cache 5 min). Lista vazia = conta sem vínculo; aí chame `eva_patient_portal_self_registration_status` (`{}` → `{ accountOnly, clinicLinkPending }`).

| kind/name                               | args                                                                                                                 | data                                                                                                  |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| rpc `eva_clinic_patient_self_context`   | `{}`                                                                                                                 | `SelfContext`                                                                                         |
| rpc `eva_clinic_patient_readiness`      | `{ p_empresa_id, p_product_id, p_beneficiary_client_id }`                                                            | `Readiness`                                                                                           |
| rpc `eva_client_health_snapshot`        | idem                                                                                                                 | `HealthSnapshot` (se `!authLinked`, não chame)                                                        |
| rpc `eva_client_payment_snapshot`       | `{ p_empresa_id, p_product_id }`                                                                                     | `PaymentSnapshot` (só titular)                                                                        |
| rpc `eva_patient_consultation_history`  | `{ p_limit?: 1..100 }`                                                                                               | `ConsultationHistory`                                                                                 |
| rpc `eva_clinic_appointment_request`    | `{ p_empresa_id, p_product_id, p_beneficiary_client_id, p_specialty, p_date, p_time, p_doctor?, p_idempotency_key }` | `AppointmentRequestResult`                                                                            |
| function `eva-clinic-catalog`           | `CatalogArgs`                                                                                                        | `CatalogResult`                                                                                       |
| function `eva-clinic-appointment`       | `{ request_id, action: "recheck" \| "commit" }` (exatamente 2 chaves)                                                | `AppointmentResult`                                                                                   |
| function `eva-clinic-emergency-session` | `EmergencyOpenArgs` \| `EmergencyCancelArgs` \| `EmergencyCancelStatusArgs`                                          | `EmergencyOpenResult` \| `EmergencyCancelResult` \| `{ ok: true, available, externalEffects: false }` |
| function `eva-patient-plan-checkout`    | `CheckoutConsultationArgs` (PIX de consulta) e demais formas                                                         | `CheckoutResult`                                                                                      |

Regras de uso:

- **PA:** abrir com `idempotency_key` novo (UUID) a cada toque. `ok: true` → abrir `sessionUrl` (sala da LSX) na WebView. `status: "IN_PROGRESS" | "UNKNOWN"` → **não repetir às cegas**; mostrar "estamos confirmando" e reler `eva_clinic_patient_readiness` a cada 10 s (até 5 min; `RECONCILIATION_PENDING` libera depois). Fila de vídeo é da LSX, dentro da sala. Cancelar: `cancel_status` antes de mostrar o botão; `cancel` → `outcome`.
- **Especialista:** `specialties` → `business_days(specialty)` → `available_times(specialty,date)` → `doctors(specialty,date,time)` → `eva_clinic_appointment_request` → `recheck` → se `paymentRequired && !paid` → PIX → `commit`. `status: "UNKNOWN"` = não repetir. Erro `clinic_payment_required` no commit = pagar antes.
- **PIX:** `eva-patient-plan-checkout` com `{ consultation_request_id: request.id, expected_cents, idempotency_key }` (mesma chave por intenção usuário+pedido+valor). `status: "CREATED"` traz `pix` e `paymentUrl`. Confirmação por polling (a EVA não tem): a cada 5 s por até 15 min, `eva_clinic_paid_consultation_context` (consulta) ou `eva_client_payment_snapshot` (plano), com o app em primeiro plano.
- **Links externos:** `sessionUrl` só `https:`, sem usuário/senha/porta/hash, host na allowlist do app (`portal.mobimedical.com.br` e os da LSX que a EVA aceitar). `paymentUrl`/`invoiceUrl` só `https://asaas.com/…` ou `https://www.asaas.com/…`, sem usuário/senha/porta/hash (mesma regra de `isSafePatientPaymentUrl`).
- **QR do PIX:** `qrCodeBase64` é PNG sem prefixo (`^iVBORw0KGgo…`, 100..200000, múltiplo de 4). `copyPaste` casa `^000201[\x20-\x7E]+6304[0-9A-Fa-f]{4}$`, 50..512, com CRC16-CCITT válido. Inválido → esconda o PIX e ofereça `paymentUrl`.

## 6. Códigos de erro (resumo)

| HTTP    | código                                                                                                                  | o app faz                                                             |
| ------- | ----------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| 400     | `invalid_client`                                                                                                        | bug do app (cabeçalhos)                                               |
| 400     | `invalid_request`                                                                                                       | bug do app / campo inválido                                           |
| 400     | `registration_name_invalid` · `registration_cpf_invalid` · `registration_phone_invalid` · `registration_phone_landline` | marca o campo                                                         |
| 400     | `pin_too_simple`                                                                                                        | "Escolha um PIN menos óbvio"                                          |
| 400     | `pin_invalid`                                                                                                           | "CPF ou PIN incorretos"                                               |
| 400     | `otp_invalid`                                                                                                           | "Código incorreto ou vencido"                                         |
| 400/403 | `patient_*` · `clinic_*` · `sales_*` · `postpaid_*`                                                                     | mensagem por código (mesmo mapa do portal)                            |
| 400     | `patient_operation_failed`                                                                                              | "Não foi possível concluir. Tentar novamente"                         |
| 401     | `access_token_expired` · `access_token_invalid`                                                                         | `/refresh` e repete 1 vez                                             |
| 401     | `session_revoked`                                                                                                       | apaga tokens → Entrar                                                 |
| 401     | `authentication_required`                                                                                               | apaga tokens → Entrar                                                 |
| 423     | `session_locked`                                                                                                        | mantém tokens → pede PIN (`pin/login`) e repete                       |
| 403     | `verification_required`                                                                                                 | tela "Confirme seu WhatsApp"                                          |
| 403     | `operation_denied`                                                                                                      | "Você não tem acesso a isso"                                          |
| 403     | `client_denied`                                                                                                         | bug (Origin enviado)                                                  |
| 404     | `not_found`                                                                                                             | flag desligada ou rota errada                                         |
| 405     | `method_not_allowed`                                                                                                    | bug                                                                   |
| 409     | `policy_version_changed` · `terms_version_changed`                                                                      | relê `/legal/current` e mostra de novo                                |
| 409     | `registration_conflict`                                                                                                 | "Não foi possível concluir o cadastro. Entre com CPF e PIN ou código" |
| 409     | `already_authenticated`                                                                                                 | segue para o portal                                                   |
| 409     | `phone_in_use`                                                                                                          | "Número indisponível"                                                 |
| 426     | `app_update_required`                                                                                                   | tela de atualização                                                   |
| 400     | `pin_otp_required`                                                                                                      | mantém tokens → pede o código do WhatsApp                             |
| 429     | `pin_locked`                                                                                                            | "PIN pausado" → fluxo de código (`otp/request`)                       |
| 429     | `mobile_rate_limited` · `pin_rate_limited` · `phone_rate_limited` · `company_lookup_limited`                            | "Muitas tentativas. Aguarde alguns minutos"                           |
| 503     | `patient_auth_unavailable` · `company_lookup_unavailable`                                                               | "Sistema instável. Tentar novamente" (não desloga)                    |

## 7. Divisão com a F2 (RPCs que o BFF chama)

- `eva_patient_account_delete_request(p_reason text default null) returns jsonb` — chamada com o JWT nativo + `x-eva-patient-proof` (como o proxy). Deve devolver `{ requestId: uuid, status: "RECEIVED" | "ALREADY_OPEN", retentionNotice: string, resolution?: AccountDeleteResolution }`.
- `eva_patient_push_device_register(p_device_hash text, p_platform text, p_push_token text, p_app_version text, p_app_variant text) returns jsonb` — idem. Deve devolver `{ registered: true }`.
- `/legal/current` serve o par que o aceite exige (constantes do servidor, iguais ao registro do banco por teste). Não há RPC de versão legal.

## 8. Fluxos do app (ordem)

- Abertura: `GET /session` → `anonymous` (Entrar/Criar conta) · `pending_verification` (Confirme seu WhatsApp) · `authenticated` (gates de política/termos/PIN → portal) · `locked` (PIN).
- Entrar: `pin/login`. Esqueci PIN / primeiro acesso por código: `otp/request` → `otp/verify` → `pin`.
- Cadastro: wizard (`registration/start` por passo) → `legal/current` → `registration/complete` → `otp/verify` (reenviar = `otp/request {}`).
- Sair: `logout`. Excluir conta: `account/delete-request`.

## 9. Schemas (Zod) — copiar para o app

```ts
import { z } from "zod";

export const ErrorBody = z.object({ error: z.string(), minVersion: z.string().optional() });

export const MobileTokens = z.object({
  accessToken: z.string().regex(/^mat_[A-Za-z0-9_-]{43}$/),
  accessExpiresIn: z.number().int().positive(),
  refreshToken: z.string().regex(/^mrt_[A-Za-z0-9_-]{43}$/),
  refreshExpiresIn: z.number().int().nonnegative(),
});
/** Every response may carry new tokens. */
export const withTokens = <T extends z.ZodRawShape>(shape: T) =>
  z.object(shape).extend({ tokens: MobileTokens.optional() }).passthrough();

const Cpf = z.string().regex(/^\d{11}$/);
const Pin = z.string().regex(/^\d{4}$/);
const Otp = z.string().regex(/^\d{6}$/);
const Uuid = z.string().uuid();
const IsoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const HourMinute = z.string().regex(/^\d{2}:\d{2}$/);

export const SessionState = z.enum([
  "anonymous",
  "pending_verification",
  "authenticated",
  "locked",
  "phone_required",
]);
export const PublicUser = z.object({ id: Uuid, fullName: z.string() }).passthrough();
export const SessionResponse = withTokens({
  enabled: z.boolean(),
  state: SessionState,
  user: PublicUser.optional(),
  pinConfigured: z.boolean().optional(),
  unlockedUntil: z.string().nullable().optional(),
  phoneTail: z
    .string()
    .regex(/^\d{2}$/)
    .optional(),
  completed: z.boolean().optional(),
  existingAccount: z.boolean().optional(),
  setup: z.object({ pin: z.boolean(), privacy: z.boolean(), terms: z.boolean() }).optional(),
});

// Requests
export const RefreshRequest = z.object({ refreshToken: z.string() });
export const PinLoginRequest = z.object({ cpf: Cpf, pin: Pin });
export const OtpRequestRequest = z.union([z.object({ identifier: Cpf }), z.object({}).strict()]);
export const OtpVerifyRequest = z.object({ code: Otp, cpf: Cpf.optional() });
export const PinSetRequest = z.object({ pin: Pin, confirmation: Pin });
export const RegistrationStartRequest = z.object({
  fullName: z.string().min(3).max(160),
  cpf: Cpf,
  phone: z.string().min(10).max(20), // DDD + número, com ou sem +55
});
export const LegalAcceptance = z.object({
  versionId: z.string(),
  contentSha256: z.string().regex(/^[0-9a-f]{64}$/),
  accepted: z.literal(true),
});
export const RegistrationCompleteRequest = RegistrationStartRequest.extend({
  pin: Pin,
  pinConfirmation: Pin,
  privacy: LegalAcceptance,
  terms: LegalAcceptance,
  companyCnpj: z
    .string()
    .regex(/^\d{14}$/)
    .optional(),
  companyDetails: z.record(z.unknown()).optional(), // só com companyCnpj (formato do portal)
});
export const CompanyLookupRequest = z.object({ cnpj: z.string().regex(/^\d{14}$/) });
export const AccountDeleteRequest = z.object({
  confirmed: z.literal(true),
  reason: z.string().max(500).optional(),
});
export const PushRegisterRequest = z.object({
  platform: z.enum(["ios", "android"]),
  pushToken: z.string().min(16).max(512),
});
export const ProxyRequest = z.object({
  kind: z.enum(["rpc", "function"]),
  name: z.string(),
  args: z.record(z.unknown()).optional(),
});

// Responses
export const OkResponse = withTokens({ ok: z.literal(true), message: z.string().optional() });
export const RegistrationStartResponse = z.object({ ok: z.literal(true) });
export const LegalDocument = z.object({
  versionId: z.string(),
  effectiveAt: z.string(),
  contentSha256: z.string().regex(/^[0-9a-f]{64}$/),
  markdown: z.string(),
});
export const LegalCurrentResponse = z.object({ privacy: LegalDocument, terms: LegalDocument });
export const AcceptResponse = withTokens({
  accepted: z.literal(true),
  versionId: z.string(),
  contentSha256: z.string(),
  acceptedAt: z.string().nullable(),
  pending: z.boolean().optional(),
});
export const AccountDeleteResolution = z.object({
  state: z.enum(["COMPLETED", "PENDING_DEBT", "PENDING_REVIEW"]),
  debt: z
    .object({ amountCents: z.number().int(), projectedFineCents: z.number().int() })
    .nullable(),
  chargeDelivery: z.enum(["WHATSAPP_QUEUED", "NOT_SENT"]).nullable(),
});
export const AccountDeleteResponse = z.union([
  z.object({ status: z.literal("deleted") }),
  z.object({
    data: z
      .object({
        requestId: Uuid,
        status: z.enum(["RECEIVED", "ALREADY_OPEN"]),
        retentionNotice: z.string(),
        resolution: AccountDeleteResolution.optional(),
      })
      .passthrough(),
  }),
]);
export const PushRegisterResponse = z.object({
  data: z.object({ registered: z.literal(true) }).passthrough(),
});
export const ProxyResponse = <T extends z.ZodTypeAny>(data: T) => withTokens({ data });

// Proxy payloads
export const SelfContext = z.object({
  contexts: z.array(z.object({ empresaId: Uuid, productId: Uuid, beneficiaryClientId: Uuid })),
  externalEffects: z.literal(false),
});
export const ScopeArgs = z.object({
  p_empresa_id: Uuid,
  p_product_id: Uuid,
  p_beneficiary_client_id: Uuid.nullable(),
});
export const Readiness = z
  .object({
    status: z.enum([
      "AUTH_LINK_REQUIRED",
      "IDENTITY_REQUIRED",
      "PROVIDER_VERIFICATION_REQUIRED",
      "PROVIDER_NOT_READY",
      "RECONCILIATION_PENDING",
      "PAYMENT_REQUIRED",
      "READY_TO_REQUEST",
    ]),
    beneficiaryClientId: Uuid.nullable(),
    authLinked: z.boolean(),
    identityPresent: z.boolean(),
    providerVerified: z.boolean(),
    providerConfigured: z.boolean(),
    trialAvailable: z.boolean(),
    paidBenefitRecorded: z.boolean(),
    sessionStatus: z.enum(["COMMIT_PENDING", "ACTIVE", "UNKNOWN"]).nullable(),
    featureFlags: z.object({ portalPopupFilaVideo: z.boolean() }).passthrough().optional(),
    canRequest: z.boolean(),
    eligibilityConfirmed: z.literal(false),
    externalEffects: z.literal(false),
    generatedAt: z.string(),
  })
  .passthrough();
export const AppointmentRequestStatus = z.enum([
  "AWAITING_PROVIDER_RECHECK",
  "AVAILABILITY_CONFIRMED",
  "COMMIT_PENDING",
  "CONFIRMED",
  "REJECTED",
  "UNKNOWN",
]);
export const HealthSnapshot = z.object({
  snapshotClass: z.literal("EVA_CLIENT_HEALTH"),
  empresaId: Uuid,
  productId: Uuid,
  accessRole: z.enum(["HOLDER", "DEPENDENT"]),
  canViewPayments: z.boolean(),
  responsibleClientId: Uuid,
  beneficiaryClientId: Uuid,
  relationships: z.array(
    z
      .object({
        id: Uuid,
        responsible_client_id: Uuid,
        beneficiary_client_id: Uuid,
        relationship_type: z.string(),
        status: z.string(),
        valid_from: z.string(),
        valid_until: z.string().nullable(),
      })
      .passthrough(),
  ),
  entitlements: z.array(
    z
      .object({
        id: Uuid,
        entitlement_type: z.string(),
        status: z.string(),
        remaining_uses: z.number().nullable(),
        valid_from: z.string(),
        valid_until: z.string().nullable(),
      })
      .passthrough(),
  ),
  appointmentRequests: z.array(
    z
      .object({
        id: Uuid,
        requested_specialty: z.string(),
        requested_date: IsoDate,
        requested_time: z.string(),
        requested_doctor: z.string().nullable(),
        status: AppointmentRequestStatus,
        appointment_id: z.string().nullable(),
      })
      .passthrough(),
  ),
  appointments: z.array(
    z
      .object({
        id: z.string(),
        start_time: z.string(),
        end_time: z.string(),
        status: z.string(),
        specialty_name: z.string().nullable(),
        clinic_name: z.string().nullable(),
      })
      .passthrough(),
  ),
  clinicalDataBoundary: z.literal("MINIMUM_OPERATIONAL_ONLY"),
  externalEffects: z.literal(false),
  generatedAt: z.string(),
});
export const PaymentSnapshot = z.object({
  snapshotClass: z.literal("EVA_CLIENT_PAYMENTS"),
  empresaId: Uuid,
  productId: Uuid,
  open: z.array(
    z.object({
      installmentNumber: z.number().int(),
      dueDate: IsoDate,
      amountCents: z.number().int(),
      status: z.enum(["pending", "overdue"]),
      paymentUrl: z.string().nullable(),
      reusedExistingCharge: z.boolean(),
    }),
  ),
  paid: z.array(
    z.object({
      installmentNumber: z.number().int(),
      amountCents: z.number().int(),
      paidAt: z.string(),
      status: z.literal("confirmed"),
    }),
  ),
  externalEffects: z.literal(false),
  generatedAt: z.string(),
});
export const ConsultationHistory = z.object({
  enabled: z.boolean(),
  items: z.array(
    z.object({
      requestId: Uuid,
      who: z.enum(["self", "dependent"]),
      firstName: z.string().nullable(),
      specialty: z.string().nullable(),
      at: z.string().nullable(),
      status: z.enum(["CONFIRMED", "REJECTED", "PENDING"]),
    }),
  ),
  externalEffects: z.literal(false),
});
export const AppointmentRequestArgs = z.object({
  p_empresa_id: Uuid,
  p_product_id: Uuid,
  p_beneficiary_client_id: Uuid,
  p_specialty: z.string().min(1),
  p_date: IsoDate,
  p_time: HourMinute,
  p_doctor: z.string().nullable().optional(),
  p_idempotency_key: Uuid,
});
export const AppointmentRequestResult = z.object({
  request: z.object({ id: Uuid, status: AppointmentRequestStatus }).passthrough(),
  commandId: Uuid.optional(),
  next: z.literal("SERVER_PROVIDER_AVAILABILITY_RECHECK").optional(),
  replayed: z.boolean().optional(),
  externalEffects: z.literal(false),
});
export const CatalogArgs = z.discriminatedUnion("action", [
  z.object({
    action: z.literal("specialties"),
    empresa_id: Uuid,
    product_id: Uuid,
    beneficiary_client_id: Uuid.nullable().optional(),
  }),
  z.object({
    action: z.literal("business_days"),
    empresa_id: Uuid,
    product_id: Uuid,
    beneficiary_client_id: Uuid.nullable().optional(),
    specialty: z.string().min(1).max(64),
  }),
  z.object({
    action: z.literal("available_times"),
    empresa_id: Uuid,
    product_id: Uuid,
    beneficiary_client_id: Uuid.nullable().optional(),
    specialty: z.string().min(1).max(64),
    date: IsoDate,
  }),
  z.object({
    action: z.literal("doctors"),
    empresa_id: Uuid,
    product_id: Uuid,
    beneficiary_client_id: Uuid.nullable().optional(),
    specialty: z.string().min(1).max(64),
    date: IsoDate,
    time: HourMinute,
  }),
]);
export const CatalogSpecialty = z.object({
  id: z.union([z.string(), z.number()]),
  name: z.string(),
  priceRule: z.enum(["ESPECIALISTA", "PSICOLOGIA_NUTRICAO"]),
  nonSubscriberCents: z.number().int(),
  subscriberCents: z.number().int(),
});
export const CatalogDoctor = z.object({
  id: z.union([z.string(), z.number()]),
  name: z.string(),
  is_real: z.boolean().optional(),
});
export const CatalogResult = z.object({
  ok: z.literal(true),
  action: z.enum(["specialties", "business_days", "available_times", "doctors"]),
  result: z.union([z.array(CatalogSpecialty), z.array(z.string()), z.array(CatalogDoctor)]),
  externalEffects: z.literal(false),
});
export const AppointmentArgs = z
  .object({ request_id: Uuid, action: z.enum(["recheck", "commit"]) })
  .strict();
export const AppointmentResult = z.object({
  ok: z.boolean(),
  status: z.enum(["AVAILABILITY_CONFIRMED", "CONFIRMED", "COMMIT_PENDING", "REJECTED", "UNKNOWN"]),
  reason: z.string().optional(),
  effectMode: z.enum(["OFF", "SHADOW", "ACTIVE"]).optional(),
  realCommitAllowed: z.boolean().optional(),
  paymentRequired: z.boolean().optional(),
  paid: z.boolean().optional(),
  appointmentId: z.string().nullable().optional(),
  providerReference: z.string().nullable().optional(),
  blindRetryAllowed: z.literal(false).optional(),
  reconciliationPending: z.boolean().optional(),
  externalEffects: z.boolean(),
});
const Scope = { empresa_id: Uuid, product_id: Uuid, beneficiary_client_id: Uuid };
export const EmergencyOpenArgs = z
  .object({
    ...Scope,
    idempotency_key: Uuid,
    trial_provisioning_id: Uuid.optional(),
    reconcile_trial: z.boolean().optional(),
    financial_provisioning_id: Uuid.optional(),
    reconcile_financial: z.boolean().optional(),
  })
  .strict();
export const EmergencyCancelArgs = z.object({ action: z.literal("cancel"), ...Scope }).strict();
export const EmergencyCancelStatusArgs = z
  .object({ action: z.literal("cancel_status"), ...Scope })
  .strict();
export const EmergencyOpenResult = z.union([
  z.object({
    ok: z.literal(true),
    status: z.literal("ACTIVE"),
    attemptId: z.string().nullable(),
    consultationCode: z.string(),
    sessionUrl: z.string().url(),
    reused: z.boolean(),
    created: z.boolean().optional(),
    previousSessionClosed: z.literal(true).optional(),
    externalEffects: z.boolean(),
  }),
  z.object({
    ok: z.literal(false),
    status: z.enum(["IN_PROGRESS", "UNKNOWN"]),
    reason: z.enum(["clinic_reconciliation_pending", "provider_outcome_unknown"]),
    blindRetryAllowed: z.literal(false),
    externalEffects: z.boolean(),
    externalOutcomeUnknown: z.literal(true).optional(),
  }),
]);
export const EmergencyCancelResult = z.object({
  ok: z.boolean(),
  outcome: z.enum([
    "CANCELED",
    "ALREADY_ENDED",
    "IN_CARE",
    "NOT_OPEN",
    "UNAVAILABLE",
    "NOT_CONFIRMED",
  ]),
  newVisitAvailable: z.boolean().optional(),
  externalEffects: z.boolean(),
});
export const CheckoutConsultationArgs = z
  .object({
    consultation_request_id: Uuid,
    expected_cents: z.number().int().positive().max(1_000_000),
    idempotency_key: Uuid,
  })
  .strict();
export const PatientPix = z.object({
  qrCodeBase64: z
    .string()
    .regex(/^iVBORw0KGgo[A-Za-z0-9+/]+={0,2}$/)
    .min(100)
    .max(200_000),
  copyPaste: z
    .string()
    .min(50)
    .max(512)
    .regex(/^000201[\x20-\x7E]+6304[0-9A-Fa-f]{4}$/),
  expiresAt: z.string().nullable(),
});
export const CheckoutResult = z
  .object({
    status: z.enum(["DRAFT_PREPARED", "CREATED", "IN_PROGRESS", "REVIEW", "UNKNOWN"]),
    consultationId: z.string().optional(),
    subscriptionId: z.string().nullable().optional(),
    amountCents: z.number().int().optional(),
    paymentUrl: z.string().nullable().optional(),
    pix: PatientPix.nullable().optional(),
    billingType: z.literal("CREDIT_CARD").optional(),
    benefitActivated: z.literal(false),
    blindRetryAllowed: z.literal(false).optional(),
    externalEffects: z.boolean(),
  })
  .passthrough();
```

Notas de tipo: campos com `.passthrough()` podem crescer sem quebrar o app; enums novos exigem v1.1 deste contrato. `pix` só vem com `status: "CREATED"`. A Edge não devolve id de pagamento: a confirmação vem pelo polling da seção 5.
