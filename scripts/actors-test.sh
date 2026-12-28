#!/usr/bin/env bash
set -euo pipefail
context=${1:?Pass a disposable kind context}
[[ $context == kind-* ]] || exit 1
kube=(kubectl --context "$context" -n actors-test)
"${kube[@]}" create namespace actors-test
"${kube[@]}" label namespace actors-test pod-security.kubernetes.io/enforce=restricted
# Exercise the chart Ingress through a single origin resolvable inside kind.
helm install traefik traefik --repo https://traefik.github.io/charts --version 43.3.1 \
  --kube-context "$context" -n actors-test --wait --skip-crds \
  --set service.spec.type=ClusterIP,providers.kubernetesCRD.enabled=false,providers.kubernetesGateway.enabled=false
options=(--kube-context "$context" -n actors-test --wait --timeout 7m
  --set actors.enabled=true,actors.mode=bundled
  --set doop.publicURL=http://traefik.actors-test.svc.cluster.local,actors.signupCap=1
  --set ingress.enabled=true,ingress.className=traefik
  --set storage.type=local,persistence.enabled=true)
# Start with the last separate runtime and exercise its existing SQLite data.
helm install doop doop --repo https://nezdemkovski.github.io/doop-kubernetes --version 0.1.3 "${options[@]}"
check() {
  "${kube[@]}" exec -i deploy/doop -c doop -- node --input-type=module - "$@" <<'JS'
import assert from 'node:assert/strict'
const origin = process.env.BETTER_AUTH_URL
// Allow the Ingress controller to discover the replacement app endpoint.
for (let attempt = 0; attempt < 30; attempt++) {
  const health = await fetch(origin + '/healthz', { signal: AbortSignal.timeout(2000) }).catch(() => null)
  if (health?.ok && (await health.json()).ok) break
  await new Promise(resolve => setTimeout(resolve, 1000))
}
const id = process.argv[2]
let cookie = ''
async function request(path, data) {
  const res = await fetch(origin + path, {
    method: data ? 'POST' : 'GET', headers: { origin, cookie, 'content-type': 'application/json' },
    body: JSON.stringify(data), signal: AbortSignal.timeout(60000)
  })
  assert.ok(res.ok, path + ' returned ' + res.status)
  if (!cookie) cookie = res.headers.getSetCookie().map(s => s.split(';')[0]).join('; ')
  return res.json()
}
await request(id ? '/api/auth/sign-in/email' : '/api/auth/sign-up/email',
  { name: 'Actor check', email: 'actor@example.test', password: 'a-chart-test-password' })
const canvas = id ? await request('/api/canvases/' + id) : await request('/api/canvases', { name: 'Actor' })
assert.equal(canvas.frameStore, 'actor')
const path = '/api/canvases/' + canvas.id
const frame = id ? canvas.frames[0] : await request(path + '/frames', { name: 'Hero', html: '<p>Durable</p>' })
assert.match(frame.html, /Durable/)
const ticket = await request(path + '/actor?frameId=' + frame.id)
const url = new URL(ticket.websocketUrl)
assert.equal(url.origin, origin.replace(/^http/, 'ws'))
assert.equal(url.pathname, '/v1/socket')
assert.ok(url.searchParams.has('key'))
const socket = new WebSocket(ticket.websocketUrl)
// A state broadcast can race the initial index when the app reconnects.
const index = await new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(Error('Actor index timed out')), 15000)
  socket.onmessage = event => {
    const message = JSON.parse(event.data)
    if (message.type === 'frames-index') resolve(message)
  }
  socket.onclose = event => reject(Error('Actor socket closed early: ' + event.code))
  socket.onerror = () => reject(Error('Actor socket failed'))
  socket.addEventListener('close', () => clearTimeout(timer))
}).finally(() => socket.close())
assert.ok(index.frames.some(item => item.id === frame.id && item.htmlLength > 0))
console.log(canvas.id)
JS
}
canvas=$(check)
[[ -n "$canvas" ]]
key_hash() {
  "${kube[@]}" get secret doop-runtime -o jsonpath='{.data.DURABLE_ACTORS_API_KEY}' | shasum -a 256
}
before=$(key_hash)
claim=$("${kube[@]}" get pvc/doop-actors-data -o jsonpath='{.metadata.uid}')
helm upgrade doop charts/doop --reset-values "${options[@]}"
[[ $("${kube[@]}" get pvc/doop-actors-data -o jsonpath='{.metadata.uid}') == "$claim" ]]
image() {
  "${kube[@]}" get deploy/"$1" -o jsonpath='{.spec.template.spec.containers[0].image}'
}
[[ $(image doop) == "$(image doop-actors)" ]]
[[ $(check "$canvas") == "$canvas" ]]
[[ $(key_hash) == "$before" ]]
"${kube[@]}" rollout restart deploy/doop-actors
"${kube[@]}" rollout status deploy/doop-actors --timeout=5m
"${kube[@]}" rollout restart deploy/doop
"${kube[@]}" rollout status deploy/doop --timeout=5m
[[ $(check "$canvas") == "$canvas" ]]

retained() {
  "${kube[@]}" get pvc/doop-actors-data secret/doop-runtime -o jsonpath='{range .items[*]}{.metadata.uid}{"\n"}{end}'
}
uids=$(retained)
[[ -n "$uids" ]]
helm uninstall doop --kube-context "$context" -n actors-test --wait
[[ $(retained) == "$uids" ]]
