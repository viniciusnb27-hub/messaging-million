# Imagem ÚNICA do front do GestorFlow: serve N clientes. O cliente é resolvido
# em runtime pelo host (RPC gestor.get_tenant_runtime), sem build por cliente.
#
# - lockfile congelado (build falha se pnpm-lock.yaml estiver desatualizado);
# - VITE_TENANT_HOST_RUNTIME=true liga a resolução pelo domínio;
# - VITE_TENANT_STATIC_FALLBACK=false: perfis estáticos só como rede de segurança
#   (passe true no build enquanto Celomar/Luto dependerem deles);
# - modo real fixo (sem demonstração), sem mapas de código, CSP presa ao Supabase.
# Só recebe valores públicos; nenhum segredo entra na imagem.
FROM node:22-alpine AS build
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile

ARG VITE_APP_NAME="GestorFlow"
ARG VITE_API_URL=/api
ARG VITE_PRODUCT_CODE=YATTA_GESTOR_NEGOCIOS
ARG VITE_TENANT_STATIC_FALLBACK=false
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_ANON_KEY
ENV VITE_APP_NAME=$VITE_APP_NAME
ENV VITE_USE_MOCKS=false
ENV VITE_API_URL=$VITE_API_URL
ENV VITE_PRODUCT_CODE=$VITE_PRODUCT_CODE
ENV VITE_TENANT_HOST_RUNTIME=true
ENV VITE_TENANT_STATIC_FALLBACK=$VITE_TENANT_STATIC_FALLBACK
ENV VITE_SUPABASE_URL=$VITE_SUPABASE_URL
ENV VITE_SUPABASE_ANON_KEY=$VITE_SUPABASE_ANON_KEY
ENV VITE_SOURCEMAP=false

RUN test -n "$VITE_SUPABASE_URL" && test -n "$VITE_SUPABASE_ANON_KEY"
RUN pnpm --filter @yatta/web build
RUN find apps/web/dist -name '*.map' -delete
RUN origin="$(node -e 'const u=new URL(process.argv[1]);if(u.protocol!=="https:"){console.error("VITE_SUPABASE_URL precisa ser https.");process.exit(1)}console.log(u.origin)' "$VITE_SUPABASE_URL")" \
  && ws_origin="wss://${origin#https://}" \
  && sed -e "s#__SUPABASE_ORIGIN__#${origin}#g" -e "s#__SUPABASE_WS_ORIGIN__#${ws_origin}#g" \
    apps/web/nginx.real.conf > /tmp/default.conf \
  && ! grep -q '__SUPABASE_' /tmp/default.conf

FROM nginx:1.27-alpine
COPY --from=build /app/apps/web/dist /usr/share/nginx/html
COPY --from=build /tmp/default.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
