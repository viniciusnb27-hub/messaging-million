# syntax=docker/dockerfile:1.7

ARG GIT_SHA=unknown

FROM oven/bun:1.3.14 AS dependencies
WORKDIR /app
COPY package.json bun.lock ./
# xlsx comes from this vendored tarball (file:vendor/...), not from cdn.sheetjs.com.
COPY vendor ./vendor
RUN bun install --frozen-lockfile

FROM dependencies AS build
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_PUBLISHABLE_KEY
ARG VITE_EVA_RELEASE_SHA=unknown
ARG VITE_EVA_UI_RELEASE_MODE=off
ENV VITE_SUPABASE_URL=$VITE_SUPABASE_URL
ENV VITE_SUPABASE_PUBLISHABLE_KEY=$VITE_SUPABASE_PUBLISHABLE_KEY
ENV VITE_EVA_RELEASE_SHA=$VITE_EVA_RELEASE_SHA
ENV VITE_EVA_UI_RELEASE_MODE=$VITE_EVA_UI_RELEASE_MODE
COPY . .
RUN bun run build:linux

FROM node:22.22.1-alpine AS runtime
ARG GIT_SHA
ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=3000 \
    GIT_SHA=$GIT_SHA
LABEL org.opencontainers.image.revision=$GIT_SHA \
      com.yatta.eva.release=$GIT_SHA
WORKDIR /app
RUN addgroup --system eva && adduser --system --ingroup eva eva
COPY --from=build --chown=eva:eva /app/.output ./.output
COPY --from=build --chown=eva:eva /app/scripts/eva-scheduler.mjs ./scripts/eva-scheduler.mjs
USER eva
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 CMD ["node", "-e", "fetch('http://127.0.0.1:3000/readyz').then((response) => process.exit(response.ok ? 0 : 1)).catch(() => process.exit(1))"]
CMD ["node", ".output/server/index.mjs"]
