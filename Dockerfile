# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
FROM node:26.15.0-alpine@sha256:86e5f875d14818ce8131f24a3e8936c20694140045b8f03b645e60534852424e AS yarn-base
# Node 25+ images no longer bundle Corepack or Yarn, so install Yarn Classic for the build stages.
RUN npm install --global --no-audit --no-fund yarn@1.22.22

FROM yarn-base AS deps
WORKDIR /usr/src/app
COPY package.json ./
COPY yarn.lock ./
RUN --mount=type=cache,id=littlelink-yarn-v1-cache-v2,target=/usr/local/share/.cache/yarn/v6,sharing=locked \
    yarn install --frozen-lockfile --check-files --network-timeout 600000

FROM yarn-base AS node-build
WORKDIR /usr/src/app
COPY --from=deps /usr/src/app/node_modules ./node_modules
COPY package.json ./
COPY yarn.lock ./
COPY src ./src
COPY public ./public
COPY app ./app
COPY next.config.ts ./
COPY tsconfig.json ./
COPY tsconfig.server.json ./
COPY next-env.d.ts ./
COPY server.ts ./
ENV NEXT_TELEMETRY_DISABLED=1
RUN --mount=type=cache,id=littlelink-next-cache-v2,target=/usr/src/app/.next/cache,sharing=locked yarn build
RUN rm -rf \
    .next/standalone/node_modules/@img/sharp-libvips-linux-* \
    .next/standalone/node_modules/@img/sharp-linux-*

FROM node:26.15.0-alpine@sha256:86e5f875d14818ce8131f24a3e8936c20694140045b8f03b645e60534852424e
WORKDIR /usr/src/app
ENV NODE_ENV=production
ENV HOSTNAME=0.0.0.0
ENV PORT=3000
ENV NEXT_TELEMETRY_DISABLED=1
# The digest-pinned base freezes Alpine's packages at the image's build date, so OS CVEs that Alpine
# has already fixed pile up and fail the Trivy gate (Dec 2 2026: busybox CVE-2026-140044 and OpenSSL
# CVE-2026-107494 / -124709). Upgrade them here, on every release build: the workflow passes its run
# id, and a new ARG value is a cache miss for this RUN, so a cached copy of this layer can't keep the
# old packages. Same approach as cspa-website and wilkesengineering.
ARG APK_UPGRADE_RUN=local
RUN echo "apk upgrade for build ${APK_UPGRADE_RUN}" && apk upgrade --no-cache
# Strip npm and corepack from the runtime image. Nothing here runs them -- the entrypoint is
# `node server.js` and every install happened in earlier stages. npm vendors its own dependency
# tree, which scanners flag even though it is never executed; removing it beats suppressing them.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx            /usr/local/lib/node_modules/corepack /usr/local/bin/corepack
COPY --from=node-build --chown=node:node /usr/src/app/.next/standalone ./
COPY --from=node-build --chown=node:node /usr/src/app/.next/static ./.next/static
COPY --from=node-build --chown=node:node /usr/src/app/public ./public
USER node
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD wget --no-verbose --tries=1 --spider http://127.0.0.1:3000/healthcheck || exit 1
CMD [ "node", "server.js" ]
