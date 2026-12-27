// The Documents connector: an MCP server on a public web address, so that
// Claude on the claude.ai website, in its apps and on a phone can save a
// document's link to the user's shelf the way Claude on the Mac already does
// through documents-mcp.
//
// Claude cannot reach anyone's Mac, so a link Claude saves waits here until
// the Documents app on the Mac collects it, and is deleted once collected.
// Only a document's link, title, project and type are kept; never its content.
//
// How a person connects:
//   1. Documents on the Mac asks for a pairing code (POST /device/pair).
//   2. They add this connector's address in Claude (Customize → Connectors).
//   3. Claude sends them to /authorize, where they type the code. That ties
//      their Claude sign-in to their Mac. This is the usual MCP sign-in
//      (OAuth 2.1 with PKCE and dynamic client registration), so no account,
//      email or password is needed.
//
// Everything here is plain web-standard JavaScript (Request in, Response out)
// with no packages, so it runs on Vercel and on one's own computer alike.

import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto'

export const version = '1.0.0'
const protocols = ['2025-06-18', '2025-03-26', '2024-11-05']

const pairingSeconds = 10 * 60
const codeSeconds = 5 * 60
const repeatSeconds = 2 * 60
const accessSeconds = 60 * 60
const inboxLimit = 500
const letters = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789' // no 0/O, 1/I/L

export const kinds = ['Build plans', 'Plans', 'Epics', 'Standards and guides', 'Designs and prototypes',
  'Reviews and reports', 'Working sessions', 'Other']

export const instructions = 'This is the user\'s personal document shelf, an app on their Mac called '
  + 'Documents: a small window that shows their saved document links as named icons. Whenever you create '
  + 'or publish a document, artifact or page for the user and have its link, or the user asks to save or '
  + 'add a link to their shelf, call save_link with the link and the document\'s real title as the user '
  + 'sees it. The shelf is kept in projects: give save_link a project only when the user says where the '
  + 'document goes, or when it plainly belongs to one of the existing projects (list_projects); otherwise '
  + 'the shelf files it by its name. Saved links appear on the shelf the next time Documents opens on the '
  + 'user\'s Mac.'

const tools = [
  {
    name: 'save_link',
    description: 'Save a document link to the user\'s shelf together with its real name.',
    inputSchema: {
      type: 'object',
      properties: {
        url: { type: 'string', description: 'The full link, starting with https://' },
        title: { type: 'string', description: 'The document\'s name as the user sees it, e.g. "Q3 budget plan"' },
        project: { type: 'string', description: 'Optional. The project to file it under, spelled as list_projects gives it. Leave out to let the shelf file it by the document\'s name.' },
        type: { type: 'string', description: `Optional. What kind of document it is, one of: ${kinds.join(', ')}. Left out, the shelf decides by the document's name.` },
      },
      required: ['url', 'title'],
    },
  },
  {
    name: 'list_projects',
    description: 'List the projects on the user\'s shelf, as the Documents app on their Mac last reported them.',
    inputSchema: { type: 'object', properties: {} },
  },
]

// MARK: - Small helpers

const base64url = (bytes) => Buffer.from(bytes).toString('base64url')
const sha256 = (text) => createHash('sha256').update(text).digest('base64url')
const random = (size = 32) => base64url(randomBytes(size))
const nowSeconds = () => Math.floor(Date.now() / 1000)

function json(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers },
  })
}

function html(body, status = 200) {
  return new Response(body, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      'x-frame-options': 'DENY',
    },
  })
}

const escape = (text) => String(text ?? '').replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`)

/** A short code a person can read off one screen and type into another: ABCD-EFGH. */
export function pairingCode() {
  const bytes = randomBytes(8)
  const code = [...bytes].map((b) => letters[b % letters.length]).join('')
  return `${code.slice(0, 4)}-${code.slice(4)}`
}

/** A typed code, tidied: small letters, spaces and dashes do not matter. */
export function tidyCode(typed) {
  const plain = String(typed ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '')
  return plain.length === 8 ? `${plain.slice(0, 4)}-${plain.slice(4)}` : null
}

/** A link worth saving: a web address on https (or http on this computer, for tests). */
export function validLink(url) {
  try {
    const parsed = new URL(url)
    return parsed.protocol === 'https:' || parsed.protocol === 'http:'
  } catch {
    return false
  }
}

const clean = (text, limit) => String(text ?? '').replace(/\s+/g, ' ').trim().slice(0, limit)

// MARK: - Signed tokens

/** Signed, so that they need not be stored: the sign-in's tokens, codes and client ids. */
function signer(secret) {
  const mac = (text) => createHmac('sha256', secret).update(text).digest('base64url')
  return {
    seal(payload) {
      const body = base64url(JSON.stringify(payload))
      return `${body}.${mac(body)}`
    },
    open(token, kind) {
      if (typeof token !== 'string') return null
      const [body, tag] = token.split('.')
      if (!body || !tag) return null
      const want = Buffer.from(mac(body))
      const got = Buffer.from(tag)
      if (want.length !== got.length || !timingSafeEqual(want, got)) return null
      let payload
      try {
        payload = JSON.parse(Buffer.from(body, 'base64url').toString('utf8'))
      } catch {
        return null
      }
      if (payload.k !== kind) return null
      if (payload.e && payload.e < nowSeconds()) return null
      return payload
    },
  }
}

// MARK: - The connector

/**
 * Makes the connector. `store` keeps the little it must remember; `secret`
 * signs its tokens; `address` is its public address, when it is not the one
 * a request came in on.
 */
export function connector({ store, secret, address }) {
  if (!secret || secret.length < 32) throw new Error('SIGNING_SECRET must be set, 32 characters or more')
  const tokens = signer(secret)

  const origin = (request) => (address || new URL(request.url).origin).replace(/\/$/, '')

  // A Mac that paired: its account, from its own token.
  async function device(request) {
    const given = (request.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '')
    if (!given) return null
    const account = await store.get(`device:${sha256(given)}`)
    return account && (await store.get(`account:${account}`)) ? account : null
  }

  // Claude's sign-in: the account an access token is for, while it still pairs.
  async function signedIn(request) {
    const given = (request.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '')
    const payload = tokens.open(given, 'access')
    if (!payload) return null
    if (!(await store.get(`account:${payload.a}`))) return null
    await store.set(`seen:${payload.a}`, nowSeconds())
    return payload.a
  }

  async function body(request) {
    const type = request.headers.get('content-type') ?? ''
    try {
      if (type.includes('application/json')) return await request.json()
      if (type.includes('application/x-www-form-urlencoded') || type.includes('multipart/form-data')) {
        return Object.fromEntries((await request.formData()).entries())
      }
      const text = await request.text()
      return text ? JSON.parse(text) : {}
    } catch {
      return null
    }
  }

  // MARK: Discovery

  function protectedResource(request) {
    const here = origin(request)
    return json({
      resource: `${here}/mcp`,
      authorization_servers: [here],
      bearer_methods_supported: ['header'],
      resource_name: 'Documents',
    })
  }

  function authorizationServer(request) {
    const here = origin(request)
    return json({
      issuer: here,
      authorization_endpoint: `${here}/authorize`,
      token_endpoint: `${here}/token`,
      registration_endpoint: `${here}/register`,
      response_types_supported: ['code'],
      grant_types_supported: ['authorization_code', 'refresh_token'],
      code_challenge_methods_supported: ['S256'],
      token_endpoint_auth_methods_supported: ['none'],
      scopes_supported: ['shelf'],
    })
  }

  // MARK: Sign-in

  async function register(request) {
    const asked = await body(request)
    const uris = Array.isArray(asked?.redirect_uris) ? asked.redirect_uris.filter((u) => typeof u === 'string') : []
    const allowed = uris.filter((u) => {
      try {
        const parsed = new URL(u)
        return parsed.protocol === 'https:' || ['localhost', '127.0.0.1'].includes(parsed.hostname)
      } catch {
        return false
      }
    })
    if (!allowed.length || allowed.length !== uris.length) {
      return json({ error: 'invalid_redirect_uri', error_description: 'redirect_uris must be https addresses' }, 400)
    }
    const name = clean(asked.client_name, 80) || new URL(allowed[0]).hostname
    const clientId = tokens.seal({ k: 'client', r: allowed, n: name })
    return json({
      client_id: clientId,
      client_id_issued_at: nowSeconds(),
      client_name: name,
      redirect_uris: allowed,
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'],
      token_endpoint_auth_method: 'none',
    }, 201)
  }

  /** The sign-in's questions, checked; or what is wrong with them. */
  function signInAsked(fields) {
    const client = tokens.open(fields.client_id, 'client')
    if (!client) return { problem: 'This sign-in link is not one Documents made. Start again from Claude.' }
    const redirect = fields.redirect_uri || client.r[0]
    if (!client.r.includes(redirect)) return { problem: 'This sign-in link sends you somewhere Documents does not know.' }
    if (fields.response_type !== 'code') return { problem: 'This sign-in link asks for something Documents does not give.' }
    if (!fields.code_challenge || (fields.code_challenge_method ?? 'plain') !== 'S256') {
      return { problem: 'This sign-in link is missing its safety check (PKCE).' }
    }
    return { client, redirect }
  }

  function page({ client, fields, problem }) {
    const kept = ['client_id', 'redirect_uri', 'response_type', 'code_challenge', 'code_challenge_method', 'state', 'scope', 'resource']
      .filter((name) => fields[name] != null)
      .map((name) => `<input type="hidden" name="${name}" value="${escape(fields[name])}">`)
      .join('')
    const host = (() => {
      try { return new URL(fields.redirect_uri || client.r[0]).hostname } catch { return '' }
    })()
    return html(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Connect Documents</title>
<style>
  :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText; }
  main { max-width: 360px; padding: 32px 24px; text-align: center; }
  h1 { font-size: 22px; margin: 0 0 8px; }
  p { color: GrayText; font-size: 15px; line-height: 1.45; margin: 0 0 20px; }
  input[name=pairing] { font: 600 24px ui-monospace, monospace; letter-spacing: 3px; text-align: center; width: 100%;
    box-sizing: border-box; padding: 12px; border-radius: 10px; border: 1px solid GrayText; text-transform: uppercase; }
  button { margin-top: 14px; width: 100%; padding: 12px; font-size: 16px; font-weight: 600; border: 0; border-radius: 10px;
    background: #2f6fed; color: white; }
  .problem { color: #c4401f; font-weight: 500; }
</style></head>
<body><main>
<h1>Connect Documents</h1>
<p>${host ? `<strong>${escape(client.n)}</strong> (${escape(host)}) wants to save documents to your shelf.` : 'Connect your shelf.'}
Open Documents on your Mac, choose <strong>Settings → Connectors → Claude on the web</strong>, and type the code it shows.</p>
${problem ? `<p class="problem">${escape(problem)}</p>` : ''}
<form method="post" action="authorize">${kept}
<input name="pairing" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" placeholder="ABCD-EFGH" maxlength="12" required autofocus>
<button type="submit">Connect</button>
</form>
</main></body></html>`, problem ? 400 : 200)
  }

  async function authorize(request) {
    const fields = request.method === 'POST'
      ? (await body(request)) ?? {}
      : Object.fromEntries(new URL(request.url).searchParams.entries())
    const asked = signInAsked(fields)
    if (asked.problem) return html(`<!doctype html><meta charset="utf-8"><title>Documents</title><p>${escape(asked.problem)}</p>`, 400)
    if (request.method !== 'POST') return page({ client: asked.client, fields })

    const code = tidyCode(fields.pairing)
    // One sign-in, by the questions Claude sent with it. The same one sent
    // twice (a double click) goes through again; the grant it gets is still
    // only good with that sign-in's own verifier.
    const asking = sha256(JSON.stringify([fields.client_id, asked.redirect, fields.code_challenge, fields.state ?? '']))
    let account = code ? await store.get(`pairing:${code}`) : null
    if (code && !account) {
      const typed = JSON.parse((await store.get(`typed:${code}`)) ?? 'null')
      if (typed?.asking === asking && typed.until > nowSeconds()) account = typed.account
      else if (typed) {
        return page({ client: asked.client, fields, problem: 'That code has already been used. If Claude shows Documents as connected, you are done and can close this page. If not, choose Reconnect in Documents for a new code.' })
      }
    }
    if (!account || !(await store.get(`account:${account}`))) {
      return page({ client: asked.client, fields, problem: 'That code is not right, or it has run out. Documents makes a new one each time you ask.' })
    }
    await store.set(`typed:${code}`, JSON.stringify({ account, asking, until: nowSeconds() + repeatSeconds }), { seconds: pairingSeconds, onlyIfNew: true })
    await store.del(`pairing:${code}`)
    const grant = tokens.seal({
      k: 'code', a: account, c: sha256(fields.client_id), r: asked.redirect, ch: fields.code_challenge,
      e: nowSeconds() + codeSeconds, n: random(12),
    })
    const back = new URL(asked.redirect)
    back.searchParams.set('code', grant)
    if (fields.state) back.searchParams.set('state', fields.state)
    return new Response(null, { status: 302, headers: { location: back.toString(), 'cache-control': 'no-store' } })
  }

  async function token(request) {
    const asked = (await body(request)) ?? {}
    const refused = (description) => json({ error: 'invalid_grant', error_description: description }, 400)
    let account
    if (asked.grant_type === 'authorization_code') {
      const grant = tokens.open(asked.code, 'code')
      if (!grant) return refused('the code is not valid or has run out')
      if (grant.c !== sha256(asked.client_id ?? '')) return refused('the code was given to another client')
      if (asked.redirect_uri && asked.redirect_uri !== grant.r) return refused('redirect_uri does not match')
      if (!asked.code_verifier || sha256(asked.code_verifier) !== grant.ch) return refused('code_verifier does not match')
      // Each code is good once.
      if (!(await store.set(`used:${grant.n}`, '1', { seconds: codeSeconds, onlyIfNew: true }))) {
        return refused('the code has been used')
      }
      account = grant.a
    } else if (asked.grant_type === 'refresh_token') {
      const kept = tokens.open(asked.refresh_token, 'refresh')
      if (!kept) return refused('the refresh token is not valid')
      account = kept.a
    } else {
      return json({ error: 'unsupported_grant_type' }, 400)
    }
    if (!(await store.get(`account:${account}`))) return refused('this Mac is no longer paired')
    if (asked.grant_type === 'authorization_code') await store.set(`signedin:${account}`, Date.now())
    await store.set(`seen:${account}`, nowSeconds())
    return json({
      access_token: tokens.seal({ k: 'access', a: account, e: nowSeconds() + accessSeconds }),
      token_type: 'Bearer',
      expires_in: accessSeconds,
      refresh_token: tokens.seal({ k: 'refresh', a: account, n: random(12) }),
      scope: 'shelf',
    })
  }

  // MARK: MCP

  async function callTool(account, name, args = {}) {
    const said = (text, isError = false) => ({ content: [{ type: 'text', text }], isError })
    if (name === 'save_link') {
      const url = clean(args.url, 2048)
      const title = clean(args.title, 300)
      if (!validLink(url)) return said('url must be a web link starting with https://', true)
      if (!title) return said('title must not be empty', true)
      const inbox = `inbox:${account}`
      if ((await store.hlen(inbox)) >= inboxLimit) {
        return said('The shelf has too many links waiting. Ask the user to open Documents on their Mac, which collects them.', true)
      }
      const id = random(9)
      const project = clean(args.project, 120)
      const type = kinds.find((k) => k.toLowerCase() === clean(args.type, 60).toLowerCase())
      await store.hset(inbox, id, JSON.stringify({ id, url, title, project: project || undefined, type, savedAt: nowSeconds() }))
      return said(`Saved to the shelf as "${title}"${project ? ` under "${project}"` : ''}. It appears in Documents on the user's Mac the next time the app opens.`)
    }
    if (name === 'list_projects') {
      const known = JSON.parse((await store.get(`projects:${account}`)) ?? '[]')
      return said(known.length
        ? `${known.join('\n')}\n(As Documents on the user's Mac last reported them.)`
        : 'No projects are known yet: Documents on the user\'s Mac reports them when it opens.')
    }
    return null
  }

  async function answer(account, message) {
    const { id, method, params } = message ?? {}
    const reply = (result) => ({ jsonrpc: '2.0', id, result })
    const fail = (code, text) => ({ jsonrpc: '2.0', id: id ?? null, error: { code, message: text } })
    if (!message || message.jsonrpc !== '2.0' || typeof method !== 'string') return fail(-32600, 'invalid request')
    if (id === undefined) return null // a notification: nothing to say back
    switch (method) {
      case 'initialize': {
        const wanted = params?.protocolVersion
        return reply({
          protocolVersion: protocols.includes(wanted) ? wanted : protocols[0],
          capabilities: { tools: {} },
          serverInfo: { name: 'documents', title: 'Documents', version },
          instructions,
        })
      }
      case 'ping':
        return reply({})
      case 'tools/list':
        return reply({ tools })
      case 'tools/call': {
        const result = await callTool(account, params?.name, params?.arguments)
        return result ? reply(result) : fail(-32602, `there is no tool named ${params?.name}`)
      }
      default:
        return fail(-32601, `${method} is not something this connector does`)
    }
  }

  async function mcp(request) {
    if (request.method === 'GET') return new Response(null, { status: 405, headers: { allow: 'POST' } })
    if (request.method === 'DELETE') return new Response(null, { status: 204 })
    const account = await signedIn(request)
    if (!account) {
      return json({ error: 'invalid_token', error_description: 'Sign in to Documents first' }, 401, {
        'www-authenticate': `Bearer resource_metadata="${origin(request)}/.well-known/oauth-protected-resource"`,
      })
    }
    const message = await body(request)
    if (message === null) return json({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'not JSON' } }, 400)
    if (Array.isArray(message)) {
      const replies = (await Promise.all(message.map((m) => answer(account, m)))).filter(Boolean)
      return replies.length ? json(replies) : new Response(null, { status: 202 })
    }
    const reply = await answer(account, message)
    return reply ? json(reply) : new Response(null, { status: 202 })
  }

  // MARK: The Mac's side

  async function pair(request) {
    let account = await device(request)
    let deviceToken
    if (!account) {
      // A Mac that has not paired before: a new, nameless account for it.
      account = random(16)
      deviceToken = random(32)
      await store.set(`account:${account}`, JSON.stringify({ since: nowSeconds(), device: sha256(deviceToken) }))
      await store.set(`device:${sha256(deviceToken)}`, account)
    }
    let code
    do {
      code = pairingCode()
    } while (!(await store.set(`pairing:${code}`, account, { seconds: pairingSeconds, onlyIfNew: true })))
    return json({ deviceToken, code, expiresIn: pairingSeconds, address: `${origin(request)}/mcp` })
  }

  /**
   * Whether Claude has signed in, and when it last came. A Mac can be paired
   * with no Claude signed in. Claude does not say when it is disconnected, so
   * neither does this: a long silence is all there is to see.
   */
  async function status(request) {
    const account = await device(request)
    if (!account) return json({ error: 'not paired' }, 401)
    const time = async (key) => Number(await store.get(`${key}:${account}`)) || null
    return json({ signedInAt: await time('signedin'), seenAt: await time('seen') })
  }

  async function inbox(request) {
    const account = await device(request)
    if (!account) return json({ error: 'not paired' }, 401)
    const waiting = Object.values(await store.hgetall(`inbox:${account}`)).map((text) => JSON.parse(text))
    waiting.sort((a, b) => a.savedAt - b.savedAt)
    return json({ links: waiting })
  }

  async function collected(request) {
    const account = await device(request)
    if (!account) return json({ error: 'not paired' }, 401)
    const ids = ((await body(request))?.ids ?? []).filter((id) => typeof id === 'string')
    await store.hdel(`inbox:${account}`, ...ids)
    return json({ removed: ids.length })
  }

  async function projects(request) {
    const account = await device(request)
    if (!account) return json({ error: 'not paired' }, 401)
    const names = ((await body(request))?.projects ?? [])
      .filter((name) => typeof name === 'string').map((name) => clean(name, 120)).filter(Boolean).slice(0, 300)
    await store.set(`projects:${account}`, JSON.stringify(names))
    return json({ projects: names.length })
  }

  async function forget(request) {
    const account = await device(request)
    if (!account) return json({ error: 'not paired' }, 401)
    const record = JSON.parse((await store.get(`account:${account}`)) ?? '{}')
    await store.del(`account:${account}`, `inbox:${account}`, `projects:${account}`, `device:${record.device}`,
      `signedin:${account}`, `seen:${account}`)
    return new Response(null, { status: 204 })
  }

  // MARK: Routing

  return async function handle(request) {
    const url = new URL(request.url)
    const path = (url.searchParams.get('__path') ?? url.pathname).replace(/\/+$/, '') || '/'
    const method = request.method
    try {
      if (path === '/.well-known/oauth-protected-resource' || path === '/.well-known/oauth-protected-resource/mcp') {
        return protectedResource(request)
      }
      if (path === '/.well-known/oauth-authorization-server' || path === '/.well-known/oauth-authorization-server/mcp'
        || path === '/.well-known/openid-configuration') {
        return authorizationServer(request)
      }
      if (path === '/register' && method === 'POST') return await register(request)
      if (path === '/authorize' && (method === 'GET' || method === 'POST')) return await authorize(request)
      if (path === '/token' && method === 'POST') return await token(request)
      if (path === '/mcp') return await mcp(request)
      if (path === '/device/pair' && method === 'POST') return await pair(request)
      if (path === '/device/status' && method === 'GET') return await status(request)
      if (path === '/device/inbox' && method === 'GET') return await inbox(request)
      if (path === '/device/inbox/collected' && method === 'POST') return await collected(request)
      if (path === '/device/projects' && method === 'PUT') return await projects(request)
      if (path === '/device' && method === 'DELETE') return await forget(request)
      if (path === '/' && method === 'GET') {
        return new Response(`Documents connector ${version}.\nAdd ${origin(request)}/mcp in Claude: Customize → Connectors → Add custom connector.\n`,
          { headers: { 'content-type': 'text/plain; charset=utf-8' } })
      }
      return json({ error: 'not found' }, 404)
    } catch (error) {
      console.error(error)
      return json({ error: 'the connector could not do that just now' }, 500)
    }
  }
}
