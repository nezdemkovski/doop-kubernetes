import assert from 'node:assert/strict'

const [origin, mode, oldCanvas, oldAsset] = process.argv.slice(2)
const credentials = { email: 'smoke@example.test', password: 'a-chart-test-password' }
const image = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR42mNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==', 'base64')
let session

async function request(path, data, contentType = 'application/json') {
  const headers = { origin, accept: 'application/json' }
  if (session) headers.cookie = session
  if (data) headers['content-type'] = contentType
  const response = await fetch(origin + path, {
    method: data ? 'POST' : 'GET',
    headers,
    body: data && (contentType === 'application/json' ? JSON.stringify(data) : data),
    signal: AbortSignal.timeout(90_000),
  })
  assert.ok(response.ok, `${path}: ${response.status} ${response.statusText}`)
  return response
}

async function assertAsset(path) {
  const response = await request(path)
  assert.equal(response.headers.get('content-type'), 'image/png')
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), image)
}

if (mode === '--after-restart') {
  const login = await request('/api/auth/sign-in/email', credentials)
  session = login.headers.getSetCookie().map((cookie) => cookie.split(';', 1)[0]).join('; ')
  const canvases = await (await request('/api/canvases')).json()
  assert.ok(canvases.some(({ id }) => id === oldCanvas))
  await assertAsset(oldAsset)
  console.log('Existing login, PostgreSQL canvas and RustFS asset verified')
} else {
  assert.deepEqual(await (await request('/healthz')).json(), { ok: true })
  const discovery = await (await request('/.well-known/oauth-protected-resource/mcp')).json()
  assert.equal(discovery.resource, origin + '/mcp')

  const signup = await request('/api/auth/sign-up/email', { ...credentials, name: 'Chart smoke test' })
  session = signup.headers.getSetCookie().map((cookie) => cookie.split(';', 1)[0]).join('; ')
  assert.ok(session)
  const canvas = await (await request('/api/canvases', { name: 'Chart smoke test' })).json()
  const asset = await (await request(`/api/canvases/${canvas.id}/assets`, image, 'image/png')).json()
  const assetPath = new URL(asset.url).pathname
  await assertAsset(assetPath)
  const frame = await (await request(`/api/canvases/${canvas.id}/frames`, {
    name: 'Chromium smoke test',
    width: 240,
    height: 160,
    html: '<!doctype html><html><body><p>Doop chart</p></body></html>',
  })).json()
  const png = await request(`/i/${frame.id}.png`)
  assert.equal(png.headers.get('content-type'), 'image/png')
  const bytes = Buffer.from(await png.arrayBuffer())
  assert.equal(bytes.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
  console.error('HTTP, MCP discovery, login, PostgreSQL, S3 asset round-trip and Chromium PNG passed')
  console.log(canvas.id, assetPath)
}
