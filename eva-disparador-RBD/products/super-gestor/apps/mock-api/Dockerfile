FROM node:22-alpine
RUN corepack enable
WORKDIR /app
COPY . .
RUN pnpm install --frozen-lockfile=false
EXPOSE 8787
CMD ["pnpm", "--filter", "@yatta/mock-api", "start"]
