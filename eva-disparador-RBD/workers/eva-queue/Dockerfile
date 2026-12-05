# syntax=docker/dockerfile:1.7

FROM oven/bun:1.3.14
WORKDIR /app

COPY package.json bun.lock ./
# xlsx comes from this vendored tarball (file:vendor/...), not from cdn.sheetjs.com.
COPY vendor ./vendor
RUN bun install --frozen-lockfile --production

COPY workers/eva-queue ./workers/eva-queue
COPY supabase/functions/_shared ./supabase/functions/_shared

ENV NODE_ENV=production \
    OUTBOUND_MESSAGES_ENABLED=false \
    EVA_RELEASE_SHA=unknown

USER bun
STOPSIGNAL SIGTERM
CMD ["bun", "workers/eva-queue/src/main.ts"]
