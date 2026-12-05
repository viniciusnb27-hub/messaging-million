# OBSOLETO: use deploy/web-gestor.Dockerfile (imagem única, cliente resolvido pelo host). Mantido só até Celomar/Luto migrarem.
# Build genérico do front em MODO REAL (banco de verdade, sem demonstração)
# para um tenant escolhido por TENANT_CONFIG_PATH. Usado pela Luto Cruzeiro do
# Sul (deploy/docker-compose.luto.yml). Não substitui o do Celomar
# (deploy/web-celomar.Dockerfile continua igual).
#
# O que ele faz:
#   1. valida o tenant e gera apps/web/src/config/tenant.generated.json a partir
#      dele (o perfil "cruzeiro" do front lê esse arquivo);
#   2. confere que o slug gerado é o de VITE_TENANT_SLUG;
#   3. faz o build com VITE_USE_MOCKS=false e sem mapas de código (.map);
#   4. falha se o bundle trouxer CNPJ, razão social ou e-mail do administrador
#      do tenant, ou qualquer .map;
#   5. serve com apps/web/nginx.real.conf (sem /api, com HSTS e CSP presa à
#      URL do Supabase do tenant).
# Só recebe valores públicos; nenhum segredo entra na imagem.
FROM node:22-alpine AS build
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile=false

ARG TENANT_CONFIG_PATH=tenants/luto-cruzeiro.json
ARG VITE_APP_NAME="Cruzeiro Life"
ARG VITE_API_URL=/api
ARG VITE_PRODUCT_CODE=CRUZEIRO_LIFE
ARG VITE_TENANT_PROFILE=cruzeiro
ARG VITE_TENANT_SLUG=luto-cruzeiro
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_ANON_KEY
ARG VITE_TENANT_RUNTIME_URL=
ENV VITE_APP_NAME=$VITE_APP_NAME
# Modo real fixo: esta imagem nunca liga a demonstração.
ENV VITE_USE_MOCKS=false
ENV VITE_API_URL=$VITE_API_URL
ENV VITE_PRODUCT_CODE=$VITE_PRODUCT_CODE
ENV VITE_TENANT_PROFILE=$VITE_TENANT_PROFILE
ENV VITE_TENANT_SLUG=$VITE_TENANT_SLUG
ENV VITE_SUPABASE_URL=$VITE_SUPABASE_URL
ENV VITE_SUPABASE_ANON_KEY=$VITE_SUPABASE_ANON_KEY
ENV VITE_TENANT_RUNTIME_URL=$VITE_TENANT_RUNTIME_URL
ENV VITE_SOURCEMAP=false

RUN test -n "$VITE_SUPABASE_URL" && test -n "$VITE_SUPABASE_ANON_KEY"
RUN pnpm tenant:validate -- --config "$TENANT_CONFIG_PATH"
RUN node -e 'const t=require("./apps/web/src/config/tenant.generated.json");if(t.slug!==process.argv[1]){console.error("Slug gerado ("+t.slug+") diferente de VITE_TENANT_SLUG ("+process.argv[1]+").");process.exit(1)}' "$VITE_TENANT_SLUG"
RUN pnpm --filter @yatta/web build
RUN find apps/web/dist -name '*.map' -delete
RUN node -e 'const fs=require("fs"),p=require("path");const t=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));const o=t.organization||{};const needles=[o.taxId,String(o.taxId||"").replace(/\D/g,""),o.legalName!==o.tradeName?o.legalName:"",(t.initialAdmin||{}).email].filter((v)=>typeof v==="string"&&v.length>=5&&!/A_DEFINIR/i.test(v));const bad=new Set();const walk=(d)=>{for(const e of fs.readdirSync(d,{withFileTypes:true})){const f=p.join(d,e.name);if(e.isDirectory()){walk(f);continue}if(f.endsWith(".map"))bad.add(f);const c=fs.readFileSync(f,"latin1");if(needles.some((s)=>c.includes(s)))bad.add(f)}};walk(process.argv[2]);if(bad.size){console.error("Bundle com CNPJ, razao social, e-mail do admin ou .map: "+[...bad].join(", "));process.exit(1)}console.log("Bundle conferido: sem CNPJ, razao social, e-mail do admin e .map.")' "$TENANT_CONFIG_PATH" apps/web/dist
# CSP do nginx presa à origem do projeto Supabase (precisa ser https).
RUN origin="$(node -e 'const u=new URL(process.argv[1]);if(u.protocol!=="https:"){console.error("VITE_SUPABASE_URL precisa ser https.");process.exit(1)}console.log(u.origin)' "$VITE_SUPABASE_URL")" \
  && ws_origin="wss://${origin#https://}" \
  && sed -e "s#__SUPABASE_ORIGIN__#${origin}#g" -e "s#__SUPABASE_WS_ORIGIN__#${ws_origin}#g" \
    apps/web/nginx.real.conf > /tmp/default.conf \
  && ! grep -q '__SUPABASE_' /tmp/default.conf

FROM nginx:1.27-alpine
COPY --from=build /app/apps/web/dist /usr/share/nginx/html
COPY --from=build /tmp/default.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
