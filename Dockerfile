# Build context: a verified upstream Doop checkout. Keep the web build and
# Node entrypoint aligned with upstream. Only the deps stage promotes the SDK.
FROM oven/bun:1.4.5@sha256:3aa040e5445efa09d75bb428a64ba50db13e2b3ac9b6b0c7f145615f62b2ee18 AS bun
WORKDIR /app
COPY package.json bun.lock ./

FROM bun AS build
RUN bun install --frozen-lockfile
COPY . .
RUN bun scripts/register-addons.mjs && bun run build

FROM bun AS deps
ENV DURABLE_ACTORS_CACHE_DIR=/opt/runtime
# The SDK compiles CanvasActor on startup. Change only its dependency group
# in the two temporary manifests, retaining every upstream version and hash.
RUN bun - <<'JS'
const name = 'durable-actors'
for (const file of ['package.json', 'bun.lock']) {
  const data = Bun.JSONC.parse(await Bun.file(file).text())
  const root = file === 'bun.lock' ? data.workspaces[''] : data
  if (!root.devDependencies[name]) throw Error('Review upstream actor dependencies')
  root.dependencies[name] = root.devDependencies[name]
  delete root.devDependencies[name]
  await Bun.write(file, JSON.stringify(data))
}
JS
RUN bun install --frozen-lockfile --production && \
    bun -e 'import {fetchRuntimeExecutablePath} from "./node_modules/durable-actors/dist/runtimeInstaller.js"; await fetchRuntimeExecutablePath()' && \
    chmod -R a+rX /opt/runtime

FROM node:26.15.1-slim
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends \
    chromium fonts-liberation fonts-dejavu-core fonts-noto-color-emoji ghostscript \
    ca-certificates libssl3 tini && rm -rf /var/lib/apt/lists/*
ENV NODE_ENV=production CHROME_PATH=/usr/bin/chromium CHROME_NO_SANDBOX=1 PORT=4400 \
    DURABLE_ACTORS_CACHE_DIR=/opt/runtime
COPY --from=deps /usr/local/bin/bun /usr/local/bin/bun
COPY --from=deps /opt/runtime /opt/runtime
COPY --from=deps /app/node_modules ./node_modules
COPY package.json bun.lock tsconfig.json ./
COPY --from=build /app/dist ./dist
COPY --from=build /app/server ./server
COPY --from=build /app/shared ./shared
COPY generated ./generated
COPY actors ./actors
EXPOSE 4400 7100
HEALTHCHECK --interval=30s --timeout=5s CMD node -e "fetch('http://localhost:'+(process.env.DURABLE_ACTORS_ENTRYPOINT?7100:4400)+'/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["node", "server/index.ts"]
