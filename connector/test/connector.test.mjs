// The whole path, as Claude and the Mac take it, on made-up data.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { connector, pairingCode, tidyCode, validLink } from '../src/app.mjs'
import { memoryStore, redisStore } from '../src/store.mjs'

const here = 'https://connector.example'
const claudeBack = 'https://claude.ai/api/mcp/auth_callback'

function setUp() {
  const store = memoryStore()
  const handle = connector({ store, secret: randomBytes(32).toString('hex'), address: here })
  const call = (path, { method = 'GET', token, json, form } = {}) => {
    const headers = {}
    if (token) headers.authorization = `Bearer ${token}`
    let body
    if (json !== undefined) {
      headers['content-type'] = 'application/json'
      body = JSON.stringify(json)
    } else if (form) {
      headers['content-type'] = 'application/x-www-form-urlencoded'
      body = new URLSearchParams(form).toString()
    }
    return handle(new Request(`${here}${path}`, { method, headers, body }))
  }
  return { store, call }
}

/** Pairs a Mac and signs Claude in, as the real flow does. */
async function signIn(call) {
  const paired = await (await call('/device/pair', { method: 'POST' })).json()
  const client = await (await call('/register', { method: 'POST', json: { client_name: 'Claude', redirect_uris: [claudeBack] } })).json()
  const verifier = randomBytes(32).toString('base64url')
  const challenge = createHash('sha256').update(verifier).digest('base64url')
  const asked = { client_id: client.client_id, redirect_uri: claudeBack, response_type: 'code',
    code_challenge: challenge, code_challenge_method: 'S256', state: 'xyz' }
  const shown = await call(`/authorize?${new URLSearchParams(asked)}`)
  assert.equal(shown.status, 200)
  const typed = paired.code.toLowerCase().replace('-', ' ')
  const sent = await call('/authorize', { method: 'POST', form: { ...asked, pairing: typed } })
  assert.equal(sent.status, 302)
  const back = new URL(sent.headers.get('location'))
  assert.equal(back.origin + back.pathname, claudeBack)
  assert.equal(back.searchParams.get('state'), 'xyz')
  const tokens = await (await call('/token', { method: 'POST', form: {
    grant_type: 'authorization_code', code: back.searchParams.get('code'), client_id: client.client_id,
    redirect_uri: claudeBack, code_verifier: verifier,
  } })).json()
  assert.ok(tokens.access_token)
  return { paired, client, verifier, code: back.searchParams.get('code'), tokens }
}

test('says where to sign in', async () => {
  const { call } = setUp()
  const refused = await call('/mcp', { method: 'POST', json: { jsonrpc: '2.0', id: 1, method: 'initialize' } })
  assert.equal(refused.status, 401)
  assert.match(refused.headers.get('www-authenticate'), /resource_metadata="https:\/\/connector\.example\/\.well-known\/oauth-protected-resource"/)
  const resource = await (await call('/.well-known/oauth-protected-resource')).json()
  assert.deepEqual(resource.authorization_servers, [here])
  const server = await (await call('/.well-known/oauth-authorization-server')).json()
  assert.equal(server.registration_endpoint, `${here}/register`)
  assert.deepEqual(server.code_challenge_methods_supported, ['S256'])
})

test('a link Claude saves waits for the Mac, then is gone', async () => {
  const { call } = setUp()
  const { paired, tokens } = await signIn(call)
  const rpc = async (method, params, id = 1) =>
    (await call('/mcp', { method: 'POST', token: tokens.access_token, json: { jsonrpc: '2.0', id, method, params } })).json()

  const hello = await rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '1' } })
  assert.equal(hello.result.protocolVersion, '2025-06-18')
  assert.match(hello.result.instructions, /save_link/)
  const note = await call('/mcp', { method: 'POST', token: tokens.access_token, json: { jsonrpc: '2.0', method: 'notifications/initialized' } })
  assert.equal(note.status, 202)
  const listed = await rpc('tools/list')
  assert.deepEqual(listed.result.tools.map((t) => t.name), ['save_link', 'list_projects'])

  await call('/device/projects', { method: 'PUT', token: paired.deviceToken, json: { projects: ['Garden', 'Kitchen'] } })
  const projects = await rpc('tools/call', { name: 'list_projects', arguments: {} })
  assert.match(projects.result.content[0].text, /Garden\nKitchen/)

  const saved = await rpc('tools/call', { name: 'save_link', arguments: {
    url: 'https://claude.ai/artifact/MadeUpId123', title: '  Seed   plan ', project: 'Garden', type: 'plans' } })
  assert.equal(saved.result.isError, false)
  const bad = await rpc('tools/call', { name: 'save_link', arguments: { url: 'ftp://x', title: 'x' } })
  assert.equal(bad.result.isError, true)

  const waiting = await (await call('/device/inbox', { token: paired.deviceToken })).json()
  assert.equal(waiting.links.length, 1)
  assert.deepEqual(
    { url: waiting.links[0].url, title: waiting.links[0].title, project: waiting.links[0].project, type: waiting.links[0].type },
    { url: 'https://claude.ai/artifact/MadeUpId123', title: 'Seed plan', project: 'Garden', type: 'Plans' })
  await call('/device/inbox/collected', { method: 'POST', token: paired.deviceToken, json: { ids: [waiting.links[0].id] } })
  const after = await (await call('/device/inbox', { token: paired.deviceToken })).json()
  assert.equal(after.links.length, 0)
})

test('the Mac can tell being paired from Claude being signed in', async () => {
  const { call } = setUp()
  const status = async (token) => (await call('/device/status', { token })).json()
  assert.equal((await call('/device/status')).status, 401)
  const alone = await (await call('/device/pair', { method: 'POST' })).json()
  assert.deepEqual(await status(alone.deviceToken), { signedInAt: null, seenAt: null })
  const { paired } = await signIn(call)
  const seen = await status(paired.deviceToken)
  assert.ok(seen.signedInAt > 0 && seen.seenAt > 0)
  // Reconnecting gives a new code to the same Mac, and a code alone is not a sign-in.
  const again = await (await call('/device/pair', { method: 'POST', token: paired.deviceToken })).json()
  assert.equal(again.deviceToken, undefined)
  assert.equal((await status(paired.deviceToken)).signedInAt, seen.signedInAt)
})

test('a sign-in sent twice goes through; a used code says so elsewhere', async () => {
  const { call } = setUp()
  const paired = await (await call('/device/pair', { method: 'POST' })).json()
  const client = await (await call('/register', { method: 'POST', json: { client_name: 'Claude', redirect_uris: [claudeBack] } })).json()
  const verifier = randomBytes(32).toString('base64url')
  const form = { client_id: client.client_id, redirect_uri: claudeBack, response_type: 'code', state: 'one',
    code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256', pairing: paired.code }
  assert.equal((await call('/authorize', { method: 'POST', form })).status, 302)
  const twice = await call('/authorize', { method: 'POST', form })
  assert.equal(twice.status, 302)
  const tokens = await call('/token', { method: 'POST', form: { grant_type: 'authorization_code', client_id: client.client_id,
    redirect_uri: claudeBack, code_verifier: verifier, code: new URL(twice.headers.get('location')).searchParams.get('code') } })
  assert.equal(tokens.status, 200)
  for (const other of [{ state: 'two' }, { code_challenge: 'another' }]) {
    const refused = await call('/authorize', { method: 'POST', form: { ...form, ...other } })
    assert.equal(refused.status, 400)
    assert.match(await refused.text(), /already been used/)
  }
  const wrong = await call('/authorize', { method: 'POST', form: { ...form, pairing: 'AAAA-AAAA' } })
  assert.match(await wrong.text(), /not right/)
})

test('a code is good once, with its own verifier, and the pairing code too', async () => {
  const { call } = setUp()
  const { client, verifier, code, paired } = await signIn(call)
  const again = await call('/token', { method: 'POST', form: {
    grant_type: 'authorization_code', code, client_id: client.client_id, redirect_uri: claudeBack, code_verifier: verifier } })
  assert.equal(again.status, 400)
  const wrong = await call('/authorize', { method: 'POST', form: {
    client_id: client.client_id, redirect_uri: claudeBack, response_type: 'code', code_challenge: 'x',
    code_challenge_method: 'S256', pairing: paired.code } })
  assert.equal(wrong.status, 400) // the pairing code was used up
  const stranger = await call(`/authorize?${new URLSearchParams({ client_id: client.client_id, redirect_uri: 'https://evil.example/cb',
    response_type: 'code', code_challenge: 'x', code_challenge_method: 'S256' })}`)
  assert.equal(stranger.status, 400)
})

test('unpairing the Mac ends Claude\'s sign-in', async () => {
  const { call } = setUp()
  const { paired, tokens } = await signIn(call)
  assert.equal((await call('/device', { method: 'DELETE', token: paired.deviceToken })).status, 204)
  const refused = await call('/mcp', { method: 'POST', token: tokens.access_token, json: { jsonrpc: '2.0', id: 1, method: 'ping' } })
  assert.equal(refused.status, 401)
  const refresh = await call('/token', { method: 'POST', form: { grant_type: 'refresh_token', refresh_token: tokens.refresh_token } })
  assert.equal(refresh.status, 400)
  assert.equal((await call('/device/inbox', { token: paired.deviceToken })).status, 401)
})

test('a paired Mac can ask for a new code and keeps its account', async () => {
  const { call } = setUp()
  const first = await (await call('/device/pair', { method: 'POST' })).json()
  const second = await (await call('/device/pair', { method: 'POST', token: first.deviceToken })).json()
  assert.equal(second.deviceToken, undefined)
  assert.notEqual(second.code, first.code)
  assert.equal(second.address, `${here}/mcp`)
})

test('codes and links', () => {
  assert.match(pairingCode(), /^[A-Z2-9]{4}-[A-Z2-9]{4}$/)
  assert.equal(tidyCode(' abcd efgh '), 'ABCD-EFGH')
  assert.equal(tidyCode('abc'), null)
  assert.ok(validLink('https://claude.ai/artifact/x'))
  assert.ok(!validLink('javascript:alert(1)'))
})

test('the Redis store speaks Upstash\'s REST commands', async () => {
  const sent = []
  const fake = async (_url, { body }) => {
    const command = JSON.parse(body)
    sent.push(command)
    const result = command[0] === 'HGETALL' ? ['a', '1', 'b', '2'] : command[0] === 'SET' ? 'OK' : null
    return { ok: true, json: async () => ({ result }) }
  }
  const store = redisStore('https://db.example', 'secret', fake)
  assert.equal(await store.set('k', 'v', { seconds: 60, onlyIfNew: true }), true)
  assert.deepEqual(await store.hgetall('h'), { a: '1', b: '2' })
  assert.deepEqual(sent[0], ['SET', 'k', 'v', 'EX', '60', 'NX'])
})
