#!/usr/bin/env bash
# Publica o EVA Flow num projeto Supabase: link, db push, deploy de todas as
# Edge Functions e lista dos segredos que ainda precisam ser cadastrados.
#
# Uso:
#   scripts/supabase-deploy.sh <project-ref> [--profile celomar|luto]
#                              [--yes] [--dry-run] [--skip-db] [--skip-functions]
#
# --profile escolhe a lista de segredos conferida no fim (o resto é igual):
#   celomar  EVA Flow / Celomar (veículos). Padrão. Ver docs/29_FLOW_AMBIENTES.md.
#   luto     Cruzeiro Life / Luto Cruzeiro do Sul. Ver docs/48 e docs/49.
#   Sem --profile, o projeto de testes da Luto já conhecido usa luto; os
#   demais usam celomar, como antes.
#
# Exemplo (projeto de testes "EVA Flow"):
#   export SUPABASE_ACCESS_TOKEN=...   # token pessoal do Supabase (não versionar)
#   export SUPABASE_DB_PASSWORD=...    # senha do banco do projeto (não versionar)
#   scripts/supabase-deploy.sh roubjeptwytkdxzgvbfh
#
# O script nunca lê, imprime nem grava valores de segredos. Ele só compara os
# NOMES já cadastrados (supabase secrets list) com a lista esperada.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FUNCTIONS_DIR="$ROOT/supabase/functions"

usage() {
  sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

PROFILE=""
PROJECT_REF=""
ASSUME_YES=false
DRY_RUN=false
SKIP_DB=false
SKIP_FUNCTIONS=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes | -y) ASSUME_YES=true ;;
    --dry-run) DRY_RUN=true ;;
    --skip-db) SKIP_DB=true ;;
    --skip-functions) SKIP_FUNCTIONS=true ;;
    --profile)
      if [[ $# -lt 2 || "$2" == -* ]]; then
        echo "Informe o perfil depois de --profile (celomar ou luto)." >&2
        exit 2
      fi
      PROFILE="$2"
      shift
      ;;
    --profile=*) PROFILE="${1#--profile=}" ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      echo "Opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [[ -n "$PROJECT_REF" ]]; then
        echo "Informe só um project-ref." >&2
        exit 2
      fi
      PROJECT_REF="$1"
      ;;
  esac
  shift
done

if [[ -z "$PROJECT_REF" ]]; then
  usage >&2
  exit 2
fi
if [[ ! "$PROJECT_REF" =~ ^[a-z0-9]{20}$ ]]; then
  echo "project-ref inválido: esperado 20 caracteres [a-z0-9]." >&2
  exit 2
fi

# Projetos conhecidos (o ref é público, está na URL; nenhuma senha aqui):
#   vfdiolmmqsaifqosfmmj  "Cruzeiro Life" = desenvolvimento da EVA. Nunca usar.
#   roubjeptwytkdxzgvbfh  EVA Flow, testes do Celomar. Só perfil celomar.
#   flonmjawybokphaljegm  Cruzeiro Life Testes, da Luto. Só perfil luto.
LUTO_TEST_REF="flonmjawybokphaljegm"
FLOW_TEST_REF="roubjeptwytkdxzgvbfh"
EVA_DEV_REF="vfdiolmmqsaifqosfmmj"

if [[ "$PROJECT_REF" == "$EVA_DEV_REF" ]]; then
  echo "O projeto $PROJECT_REF é o desenvolvimento da EVA (\"Cruzeiro Life\"). Não publique o super-gestor nele." >&2
  exit 2
fi
if [[ -z "$PROFILE" ]]; then
  if [[ "$PROJECT_REF" == "$LUTO_TEST_REF" ]]; then
    PROFILE="luto"
  else
    PROFILE="celomar"
  fi
fi
case "$PROFILE" in
  celomar | luto) ;;
  *)
    echo "Perfil desconhecido: $PROFILE (use celomar ou luto)." >&2
    exit 2
    ;;
esac
if [[ "$PROJECT_REF" == "$FLOW_TEST_REF" && "$PROFILE" != "celomar" ]]; then
  echo "O projeto $PROJECT_REF é o EVA Flow (Celomar). Use --profile celomar." >&2
  exit 2
fi
if [[ "$PROJECT_REF" == "$LUTO_TEST_REF" && "$PROFILE" != "luto" ]]; then
  echo "O projeto $PROJECT_REF é o de testes da Luto. Use --profile luto." >&2
  exit 2
fi

run() {
  printf '+'
  printf ' %q' "$@"
  printf '\n'
  if [[ "$DRY_RUN" == false ]]; then
    "$@"
  fi
}

if [[ "$DRY_RUN" == false ]] && ! command -v supabase >/dev/null 2>&1; then
  echo "Supabase CLI não encontrada. Instale: https://supabase.com/docs/guides/cli" >&2
  exit 1
fi

cd "$ROOT"

# Lista das funções a publicar: toda pasta com index.ts, menos as internas (_*).
FUNCTIONS=()
for entry in "$FUNCTIONS_DIR"/*/index.ts; do
  [[ -e "$entry" ]] || continue
  name="$(basename "$(dirname "$entry")")"
  [[ "$name" == _* ]] && continue
  FUNCTIONS+=("$name")
done

echo "Projeto Supabase: $PROJECT_REF (https://$PROJECT_REF.supabase.co)"
echo "Perfil de segredos: $PROFILE"
echo "Migrations: $(find supabase/migrations -maxdepth 1 -name '*.sql' | wc -l | tr -d ' ') arquivos"
echo "Edge Functions (${#FUNCTIONS[@]}): ${FUNCTIONS[*]}"
# Toda função precisa de entrada própria em supabase/config.toml (verify_jwt
# explícito); sem ela o Supabase publica com verify_jwt = true.
MISSING_CONFIG=()
for name in "${FUNCTIONS[@]}"; do
  grep -qxF "[functions.$name]" supabase/config.toml || MISSING_CONFIG+=("$name")
done
if [[ ${#MISSING_CONFIG[@]} -gt 0 ]]; then
  echo "Aviso: sem entrada em supabase/config.toml (verify_jwt = true): ${MISSING_CONFIG[*]}" >&2
fi
if [[ "$DRY_RUN" == true ]]; then
  echo "Modo --dry-run: nada será executado."
fi

if [[ "$ASSUME_YES" == false && "$DRY_RUN" == false ]]; then
  read -r -p "Publicar no projeto $PROJECT_REF (perfil $PROFILE)? Digite o project-ref para confirmar: " answer
  if [[ "$answer" != "$PROJECT_REF" ]]; then
    echo "Cancelado."
    exit 1
  fi
fi

if [[ -z "${SUPABASE_ACCESS_TOKEN:-}" ]]; then
  echo "Aviso: SUPABASE_ACCESS_TOKEN não definido; a CLI usará o login salvo (supabase login)."
fi

# 1. Link (usa SUPABASE_DB_PASSWORD do ambiente quando definido).
run supabase link --project-ref "$PROJECT_REF"

# 2. Migrations.
if [[ "$SKIP_DB" == false ]]; then
  run supabase db push --dry-run
  run supabase db push
else
  echo "Pulando db push (--skip-db)."
fi

# 3. Edge Functions. verify_jwt de cada função vem de supabase/config.toml.
FAILED=()
if [[ "$SKIP_FUNCTIONS" == false ]]; then
  for name in "${FUNCTIONS[@]}"; do
    if ! run supabase functions deploy "$name" --project-ref "$PROJECT_REF"; then
      FAILED+=("$name")
    fi
  done
else
  echo "Pulando deploy das Edge Functions (--skip-functions)."
fi

# 4. Segredos esperados (nome|descrição), separados por perfil. Só nomes;
#    valores nunca aparecem aqui. SUPABASE_URL, SUPABASE_ANON_KEY e
#    SUPABASE_SERVICE_ROLE_KEY já são injetados pelo Supabase e não podem ser
#    cadastrados.

# Perfil celomar: EVA Flow / Celomar (lista original, sem mudança).
celomar_secrets() {
  SECRETS=(
    "APP_ENV|staging no projeto de testes, production no de produção"
    "DATA_ENCRYPTION_KEY|chave de cifragem de dados pessoais (32 bytes aleatórios, base64)"
    "PUBLIC_PAYMENT_SECURITY_PEPPER|pepper dos hashes de CPF/CNPJ e OTP (32 bytes aleatórios)"
    "INTERNAL_API_HMAC_SECRET|Bearer exigido pelos workers internos"
    "ASAAS_API_KEY|chave da API Asaas usada como fallback (testes: chave temporária)"
    "ASAAS_ENVIRONMENT|SANDBOX ou PRODUCTION, conforme a chave"
    "ASAAS_WEBHOOK_TOKEN|token configurado no webhook do Asaas (asaas-access-token)"
    "PAGLOG_MODE|fake enquanto o Celomar usar Asaas"
    "EVA_MODE|fake enquanto não houver integração EVA no projeto"
    "EVA_WEBHOOK_SECRET|segredo do eva-sales-intent e do outbox para a EVA"
    "NOTIFICATION_MODE|fake até configurar o adaptador de notificações"
    "SIGNATURE_MODE|fake até configurar assinatura eletrônica"
    "MOBIMEDICAL_MODE|fake (Celomar não usa telemedicina)"
  )
  OPTIONAL_SECRETS=(
    "PAGLOG_WEBHOOK_SECRET|só se algum parceiro usar Paglog real"
    "PAGLOG_ADAPTER_ENDPOINT|só se algum parceiro usar Paglog real"
    "PAGLOG_ADAPTER_SECRET|só se algum parceiro usar Paglog real"
    "NOTIFICATION_ADAPTER_ENDPOINT|quando NOTIFICATION_MODE não for fake"
    "NOTIFICATION_ADAPTER_SECRET|quando NOTIFICATION_MODE não for fake"
    "EVA_EVENT_ENDPOINT|quando EVA_MODE não for fake"
    "EVA_WHATSAPP_ENDPOINT|WhatsApp da régua de cobrança pela EVA (notification-worker), quando EVA_MODE não for fake"
    "SIGNATURE_WEBHOOK_SECRET|quando SIGNATURE_MODE não for fake"
    "MOBIMEDICAL_WEBHOOK_SECRET|quando MOBIMEDICAL_MODE não for fake"
    "EVA_CNPJ_LOOKUP_URL|consulta de CNPJ via EVA (company-lookup)"
    "EVA_SUPABASE_ANON_KEY|consulta de CNPJ via EVA (company-lookup)"
    "YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET|consulta de CNPJ via EVA (company-lookup)"
  )
}

# Perfil luto: Cruzeiro Life. Gateway Asaas da própria Luto (chave e token de
# preferência no Vault, pela tela Integrações), mensagens (WhatsApp, e-mail e
# código da segunda via) pelo receptor super-gestor-messages da EVA,
# telemedicina pela EVA/LSX (vidas pós-pagas, sem segredo da LSX aqui), termo
# em papel. Nomes conferidos com Deno.env.get/getEnv no código das funções.
luto_secrets() {
  SECRETS=(
    "APP_ENV|staging nos testes da Luto; production na produção (desliga modo de mentira e código da segunda via na resposta)"
    "DATA_ENCRYPTION_KEY|chave de cifra dos dados pessoais, nova e só da Luto (32 bytes, base64); a telemedicina live também exige"
    "PUBLIC_PAYMENT_SECURITY_PEPPER|pepper dos resumos de CPF/CNPJ e OTP; valor diferente da chave de cifra"
    "INTERNAL_API_HMAC_SECRET|Bearer dos robôs internos (agendador)"
    "EVA_MESSAGES_MODE|live: WhatsApp, e-mail e código da segunda via pela EVA; fake: nada sai (simulado); off: fica na fila"
    "EVA_MESSAGES_ENDPOINT|https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-messages"
    "YATTA_SG_MESSAGES_HMAC_SECRET|assina as mensagens para a EVA (32 bytes ou mais; mesmo valor cadastrado na EVA)"
    "EVA_SUPABASE_ANON_KEY|chave pública (anon) do projeto da EVA; usada pelas mensagens, telemedicina e consulta de CNPJ"
    "EVA_TELEMEDICINE_MODE|live: envia as vidas ativas para a EVA/LSX; off: não envia (padrão)"
    "EVA_TELEMEDICINE_LIVES_ENDPOINT|https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-telemedicine-lives"
    "YATTA_SG_LIVES_HMAC_SECRET|assina as vidas da telemedicina para a EVA (32 bytes ou mais; mesmo valor cadastrado na EVA)"
    "STAFF_INVITE_REDIRECT_URL|endereço https da tela de senha da gestão (convites da equipe)"
    "PAGLOG_MODE|fake: a Luto usa Asaas (em produção fake desliga o aviso da Paglog)"
    "SIGNATURE_MODE|fake: termo assinado em papel (em produção fake desliga o aviso)"
    "MOBIMEDICAL_MODE|fake: a telemedicina vai pela EVA/LSX (live aqui também ligaria o envio de vidas)"
  )
  OPTIONAL_SECRETS=(
    "ASAAS_API_KEY|só se a chave da Luto NÃO estiver no Vault; nunca a da MobiMedical"
    "ASAAS_ENVIRONMENT|acompanha ASAAS_API_KEY: SANDBOX nos testes, PRODUCTION na produção"
    "ASAAS_WEBHOOK_TOKEN|token geral do webhook; na produção prefira o token da Luto no Vault"
    "EVA_PATIENT_PORTAL_URL|endereço https do portal do paciente na EVA, enviado junto com as vidas"
    "HEALTH_CHECK_SECRET|libera o detalhe do /health para o monitoramento"
    "PUBLIC_PAYMENT_DEMO_OTP|SÓ em teste: true devolve o código da segunda via na resposta; vale só com APP_ENV local, test ou development"
    "NOTIFICATION_MODE|só SMS e aviso interno pelo adaptador antigo; fake na Luto (WhatsApp e e-mail usam EVA_MESSAGES_MODE)"
    "NOTIFICATION_ADAPTER_ENDPOINT|só se NOTIFICATION_MODE não for fake (SMS e aviso interno)"
    "NOTIFICATION_ADAPTER_SECRET|só se NOTIFICATION_MODE não for fake (SMS e aviso interno)"
    "EVA_MODE|nome antigo: eventos para a EVA (outbox-worker); fake na Luto. Não substitui EVA_MESSAGES_MODE"
    "EVA_EVENT_ENDPOINT|eventos para a EVA (outbox-worker), só quando EVA_MODE não for fake"
    "EVA_WEBHOOK_SECRET|vendas e eventos da EVA (eva-sales-intent, outbox-worker); vendas pela EVA pendentes de contrato (L33)"
    "PUBLIC_ONBOARDING_PRIVACY_NOTICE_VERSION|versão do aviso de privacidade aprovado (cadastro público)"
    "PUBLIC_ONBOARDING_CAPTCHA_PROVIDER|turnstile ou hcaptcha, se o cadastro público for aberto"
    "PUBLIC_ONBOARDING_CAPTCHA_SECRET|segredo do CAPTCHA escolhido"
    "PUBLIC_ONBOARDING_TRUSTED_PROXY_HOPS|quantos proxies nossos ficam antes da função (padrão 0)"
    "MOBIMEDICAL_WEBHOOK_SECRET|só se MOBIMEDICAL_MODE não for fake"
    "EVA_CNPJ_LOOKUP_URL|consulta de CNPJ via EVA (company-lookup)"
    "YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET|consulta de CNPJ via EVA (company-lookup)"
  )
}

SECRETS=()
OPTIONAL_SECRETS=()
case "$PROFILE" in
  celomar) celomar_secrets ;;
  luto) luto_secrets ;;
esac

EXISTING=""
if [[ "$DRY_RUN" == false ]]; then
  # A saída lista NAME e DIGEST; guardamos só a primeira coluna.
  EXISTING="$(supabase secrets list --project-ref "$PROJECT_REF" 2>/dev/null |
    awk -F'|' 'NR > 2 { gsub(/ /, "", $1); if ($1 != "") print $1 }' || true)"
fi

has_secret() {
  [[ -n "$EXISTING" ]] && grep -qx "$1" <<<"$EXISTING"
}

# Largura da coluna de nomes: 34 (como antes) ou o maior nome do perfil + 1.
NAME_WIDTH=34
for item in "${SECRETS[@]}" "${OPTIONAL_SECRETS[@]}"; do
  name="${item%%|*}"
  if ((${#name} + 1 > NAME_WIDTH)); then
    NAME_WIDTH=$((${#name} + 1))
  fi
done

print_secrets() {
  local item name description status
  for item in "$@"; do
    name="${item%%|*}"
    description="${item#*|}"
    if [[ -z "$EXISTING" ]]; then
      status="?"
    elif has_secret "$name"; then
      status="ok"
    else
      status="FALTA"
    fi
    printf '  [%-5s] %-*s %s\n' "$status" "$NAME_WIDTH" "$name" "$description"
  done
}

echo
echo "Segredos obrigatórios das Edge Functions:"
print_secrets "${SECRETS[@]}"
echo
echo "Segredos opcionais:"
print_secrets "${OPTIONAL_SECRETS[@]}"
echo
if [[ "$PROFILE" == "luto" ]]; then
  # shellcheck disable=SC2088 # texto de exemplo para o usuário
  ENV_FILE_HINT="~/luto-$PROJECT_REF.env"
else
  # shellcheck disable=SC2088
  ENV_FILE_HINT="~/eva-flow-$PROJECT_REF.env"
fi
echo "Para cadastrar, crie um arquivo FORA do repositório (ex.: $ENV_FILE_HINT)"
echo "com linhas NOME=valor e rode:"
echo "  supabase secrets set --project-ref $PROJECT_REF --env-file $ENV_FILE_HINT"
echo "Depois apague o arquivo. Nunca cole valores em commits, issues ou chats."
echo
echo "Webhook do Asaas: https://$PROJECT_REF.supabase.co/functions/v1/asaas-webhook"
echo "Tenant runtime:   https://$PROJECT_REF.supabase.co/functions/v1/tenant-runtime"
echo "Vitrine pública:  https://$PROJECT_REF.supabase.co/functions/v1/public-showcase?tenant=celomar-patrimonio"
echo
echo "Agende (Supabase Cron ou cron externo) com POST e Authorization: Bearer <INTERNAL_API_HMAC_SECRET>:"
if [[ "$PROFILE" == "luto" ]]; then
  echo "  integration-worker, outbox-worker, notification-worker, workflow-worker"
  echo "  e scheduled-jobs-worker. A Luto não usa rental-operations (locação de veículos)."
  echo
  echo "Luto: a chave e o token do Asaas vêm da conta Asaas da PRÓPRIA Luto e entram"
  echo "pela tela Integrações (Vault). Nunca use a conta Asaas da MobiMedical aqui."
  echo "E-mails de login e convite saem pelo SMTP do painel (Authentication > SMTP)."
  echo "Passo a passo de produção: docs/49_CRUZEIRO_LIFE_PRODUCAO.md."
else
  echo "  integration-worker, outbox-worker, notification-worker, workflow-worker,"
  echo "  scheduled-jobs-worker e rental-operations (corpo {\"action\":\"run-schedule\"})."
  echo "  O scheduled-jobs-worker roda a régua de cobrança e a expiração de reservas de estoque;"
  echo "  o outbox-worker cancela no Asaas a caução cancelada no acerto da locação."
fi
echo "  Passo a passo (pg_cron + Vault ou cron da VPS) e alertas: docs/50_SUPER_GESTOR_AGENDADOR.md."

if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo
  echo "Falha no deploy de: ${FAILED[*]}" >&2
  exit 1
fi
