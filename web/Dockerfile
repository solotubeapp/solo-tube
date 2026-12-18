# syntax=docker/dockerfile:1.7
# Solo Tube web (Next.js standalone). Build from the repository root:
#   docker build -f web/Dockerfile -t solotube-web \
#     --build-arg SITE_BASE=https://watchsolotube.com --build-arg APP_BASE=https://watchsolotube.com/app \
#     --build-arg API_BASE=https://api.watchsolotube.com .
# Static pages bake SITE_BASE / APP_BASE / store URLs at build time; API_BASE is also read
# at run time for ISR refreshes. Without API_BASE the site serves the bundled preview data.

FROM node:22-alpine AS deps
WORKDIR /repo/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund

FROM node:22-alpine AS build
WORKDIR /repo/web
ARG SITE_BASE=https://solotube-preview.web.app
ARG APP_BASE=https://solotube-preview.web.app
ARG API_BASE=
ARG APP_STORE_URL=
ARG PLAY_STORE_URL=
ARG SUPPORT_EMAIL=
ENV SITE_BASE=$SITE_BASE APP_BASE=$APP_BASE API_BASE=$API_BASE APP_STORE_URL=$APP_STORE_URL \
    PLAY_STORE_URL=$PLAY_STORE_URL SUPPORT_EMAIL=$SUPPORT_EMAIL NEXT_TELEMETRY_DISABLED=1
COPY --from=deps /repo/web/node_modules ./node_modules
COPY web/ ./
# Static fallback catalog (no audio): only catalog.json and subtitles are read.
COPY deploy/web-preview/data/catalog.json /repo/deploy/web-preview/data/catalog.json
COPY deploy/web-preview/data/subs /repo/deploy/web-preview/data/subs
RUN npm run build

FROM node:22-alpine AS run
WORKDIR /app
ARG SITE_BASE=https://solotube-preview.web.app
ARG APP_BASE=https://solotube-preview.web.app
ARG API_BASE=
ARG APP_STORE_URL=
ARG PLAY_STORE_URL=
ARG SUPPORT_EMAIL=
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0 \
    SITE_BASE=$SITE_BASE APP_BASE=$APP_BASE API_BASE=$API_BASE APP_STORE_URL=$APP_STORE_URL \
    PLAY_STORE_URL=$PLAY_STORE_URL SUPPORT_EMAIL=$SUPPORT_EMAIL STATIC_DATA_DIR=/app/static-data
RUN addgroup -S web && adduser -S web -G web
COPY --from=build --chown=web:web /repo/web/.next/standalone ./
COPY --from=build --chown=web:web /repo/web/.next/static ./.next/static
COPY --from=build --chown=web:web /repo/web/public ./public
COPY --from=build --chown=web:web /repo/web/src/assets/fonts ./src/assets/fonts
COPY --from=build --chown=web:web /repo/deploy/web-preview/data/catalog.json ./static-data/catalog.json
COPY --from=build --chown=web:web /repo/deploy/web-preview/data/subs ./static-data/subs
USER web
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s CMD wget -qO- http://127.0.0.1:3000/robots.txt >/dev/null || exit 1
CMD ["node", "server.js"]
