#!/usr/bin/env bash
set -euo pipefail
context=${1:?Pass a disposable kind context}
[[ $context == kind-* ]] || exit 1
kube=(kubectl --context "$context" -n actors-test)
"${kube[@]}" create namespace actors-test
"${kube[@]}" label namespace actors-test pod-security.kubernetes.io/enforce=restricted
release=(doop charts/doop --kube-context "$context" -n actors-test --wait --timeout 7m
  --set image.repository=doop-app,image.tag=preview,image.digest=
  --set actors.enabled=true,actors.mode=bundled,actors.image.repository=doop-actor
  --set actors.publicURL=https://actors.example.com,actors.signupCap=1
  --set storage.type=local,persistence.enabled=true)
helm install "${release[@]}"
check() {
  "${kube[@]}" exec -i deploy/doop -c doop -- node --input-type=module - "$@" <<'JS'
import assert from 'node:assert/strict'
const origin = 'http://localhost:4400'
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
assert.equal(new URL(ticket.websocketUrl).origin, 'wss://actors.example.com')
console.log(canvas.id)
JS
}
canvas=$(check)
helm upgrade "${release[@]}"
"${kube[@]}" rollout restart deploy/doop-actors
"${kube[@]}" rollout status deploy/doop-actors --timeout=5m
"${kube[@]}" rollout restart deploy/doop
"${kube[@]}" rollout status deploy/doop --timeout=5m
[[ $(check "$canvas") == "$canvas" ]]
