# Base image, overridable for China-network builds (pass PI_WEB_NODE_IMAGE
# through compose). Defaults to a docker.io mirror; set it to
# "node:22-bookworm-slim" where docker.io is reachable directly.
ARG NODE_IMAGE=dockerproxy.net/library/node:22-bookworm-slim
FROM ${NODE_IMAGE} AS build

WORKDIR /app

COPY package.json package-lock.json ./
# No dependency runs install scripts. node-pty loads its prebuilt linux-x64 and linux-arm64
# binaries without them, and the root postinstall only fixes macOS binaries.
RUN npm ci --ignore-scripts

COPY . .
ENV NEXT_TELEMETRY_DISABLED=1
RUN npm run build
# What the npm package holds, as `files` in package.json: no build cache, no dev dependencies.
RUN rm -rf .next/cache && find .next -name '*.js.map' -delete && npm prune --omit=dev

ARG NODE_IMAGE
FROM ${NODE_IMAGE} AS runtime
ENV NODE_ENV=production \
    HOME=/home/node \
    PORT=30141 \
    PI_WEB_HOSTNAME=0.0.0.0 \
    PI_WEB_NO_OPEN=1

# apt → aliyun mirrors over http (handles both the deb822 sources file and
# the legacy sources.list). Not https: node:22-bookworm-slim ships no
# ca-certificates, so the TLS handshake would fail before that package can be
# installed; apt verifies packages via GPG signatures instead. This is the
# same scheme kkFileView's own base image uses.
# Packages: git is used by project tools; bash by the agent's shell tool and
# terminal; openssh-client gives git its ssh transport plus ssh-keygen and
# ssh-keyscan; curl for scripting; docker.io for the docker CLI; python3 with
# pip/venv for python scripting; npm is upgraded over the image's bundled one
# to fix an edgesOut bug.
RUN set -e; \
    if [ -f /etc/apt/sources.list.d/debian.sources ]; then \
        sed -i 's|http://deb.debian.org/debian-security|http://mirrors.aliyun.com/debian-security|g; \
                s|http://deb.debian.org/debian|http://mirrors.aliyun.com/debian|g' \
            /etc/apt/sources.list.d/debian.sources; \
    else \
        sed -i 's|http://deb.debian.org/debian-security|http://mirrors.aliyun.com/debian-security|g; \
                s|http://deb.debian.org/debian|http://mirrors.aliyun.com/debian|g; \
                s|http://security.debian.org/debian-security|http://mirrors.aliyun.com/debian-security|g' \
            /etc/apt/sources.list; \
    fi && \
    apt-get update && apt-get install -y --no-install-recommends \
      bash ca-certificates git openssh-client curl docker.io python3 python3-pip python3-venv \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g npm@12.2.2 \
    && mkdir -p /home/node/.pi/agent /home/node/.agents/skills /home/node/pi-cwd \
    && chown -R node:node /home/node/.pi /home/node/.agents /home/node/pi-cwd

# pi-web's web terminal opens $SHELL
ENV SHELL=/bin/bash

WORKDIR /app
COPY --from=build --chown=node:node /app/bin ./bin
COPY --from=build --chown=node:node /app/.next ./.next
COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/public ./public
COPY --from=build --chown=node:node /app/next.config.ts /app/package.json ./
USER node

EXPOSE 30141
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["node", "-e", "fetch(`http://127.0.0.1:${process.env.PORT}`).then(r => process.exit(r.status < 500 ? 0 : 1)).catch(() => process.exit(1))"]

CMD ["node", "bin/pi-web.js"]
