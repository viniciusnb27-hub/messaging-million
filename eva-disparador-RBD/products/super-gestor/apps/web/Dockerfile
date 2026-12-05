FROM node:22-alpine AS build
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile=false

# Padrão: demonstração da Cruzeiro Life (mock). Publicação com banco de verdade
# passa VITE_USE_MOCKS=false ou usa deploy/web-tenant.Dockerfile.
ARG VITE_APP_NAME="Cruzeiro Life"
ARG VITE_USE_MOCKS=true
ARG VITE_API_URL=/api
ARG VITE_PRODUCT_CODE=CRUZEIRO_LIFE
ARG VITE_TENANT_PROFILE=cruzeiro
ARG VITE_TENANT_SLUG=luto-cruzeiro
ARG VITE_SUPABASE_URL=http://127.0.0.1:54321
ARG VITE_SUPABASE_ANON_KEY=local-anon-key
# Mapas de código desligados; "true" só para depuração, nunca em publicação.
ARG VITE_SOURCEMAP=false
ENV VITE_APP_NAME=$VITE_APP_NAME
ENV VITE_USE_MOCKS=$VITE_USE_MOCKS
ENV VITE_API_URL=$VITE_API_URL
ENV VITE_PRODUCT_CODE=$VITE_PRODUCT_CODE
ENV VITE_TENANT_PROFILE=$VITE_TENANT_PROFILE
ENV VITE_TENANT_SLUG=$VITE_TENANT_SLUG
ENV VITE_SUPABASE_URL=$VITE_SUPABASE_URL
ENV VITE_SUPABASE_ANON_KEY=$VITE_SUPABASE_ANON_KEY
ENV VITE_SOURCEMAP=$VITE_SOURCEMAP
RUN pnpm --filter @yatta/web build
# Garantia extra: sem VITE_SOURCEMAP=true, nenhum .map vai para a imagem.
RUN if [ "$VITE_SOURCEMAP" != "true" ]; then find apps/web/dist -name '*.map' -delete; fi

FROM nginx:1.27-alpine
# nginx.conf não depende de outro serviço. Composes com o mock-api passam
# NGINX_CONF=apps/web/nginx.mock-api.conf (proxy de /api para mock-api:8787).
ARG NGINX_CONF=apps/web/nginx.conf
COPY --from=build /app/apps/web/dist /usr/share/nginx/html
COPY ${NGINX_CONF} /etc/nginx/conf.d/default.conf
EXPOSE 80
