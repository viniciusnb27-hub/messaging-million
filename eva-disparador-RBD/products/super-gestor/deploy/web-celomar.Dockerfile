# OBSOLETO: use deploy/web-gestor.Dockerfile (imagem única, cliente resolvido pelo host). Mantido só até Celomar/Luto migrarem.
# Build do front do EVA Flow para o tenant Celomar.
# Igual a apps/web/Dockerfile, com duas diferenças:
#   1. gera apps/web/src/config/tenant.generated.json a partir do tenant
#      escolhido (TENANT_CONFIG_PATH) antes do build;
#   2. aceita VITE_TENANT_RUNTIME_URL para ler a configuração do banco.
# Só recebe valores públicos; nenhum segredo entra na imagem.
FROM node:22-alpine AS build
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile=false

ARG TENANT_CONFIG_PATH=tenants/celomar-patrimonio.json
ARG VITE_APP_NAME="EVA Flow — Celomar"
ARG VITE_USE_MOCKS=false
ARG VITE_API_URL=/api
ARG VITE_PRODUCT_CODE=EVA_FLOW
ARG VITE_TENANT_PROFILE=cruzeiro
ARG VITE_TENANT_SLUG=celomar-patrimonio
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_ANON_KEY
ARG VITE_TENANT_RUNTIME_URL=
ENV VITE_APP_NAME=$VITE_APP_NAME
ENV VITE_USE_MOCKS=$VITE_USE_MOCKS
ENV VITE_API_URL=$VITE_API_URL
ENV VITE_PRODUCT_CODE=$VITE_PRODUCT_CODE
ENV VITE_TENANT_PROFILE=$VITE_TENANT_PROFILE
ENV VITE_TENANT_SLUG=$VITE_TENANT_SLUG
ENV VITE_SUPABASE_URL=$VITE_SUPABASE_URL
ENV VITE_SUPABASE_ANON_KEY=$VITE_SUPABASE_ANON_KEY
ENV VITE_TENANT_RUNTIME_URL=$VITE_TENANT_RUNTIME_URL
RUN test -n "$VITE_SUPABASE_URL" && test -n "$VITE_SUPABASE_ANON_KEY"
RUN pnpm tenant:validate -- --config "$TENANT_CONFIG_PATH"
RUN pnpm --filter @yatta/web build

FROM nginx:1.27-alpine
COPY --from=build /app/apps/web/dist /usr/share/nginx/html
# nginx.conf só serve a SPA: sobe sem o serviço mock-api.
COPY apps/web/nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
