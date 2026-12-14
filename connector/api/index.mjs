// Vercel's entry: every address is sent here (see vercel.json).
import { connector } from '../src/app.mjs'
import { storeFromEnvironment } from '../src/store.mjs'

const env = process.env
const stored = Boolean((env.KV_REST_API_URL || env.UPSTASH_REDIS_REST_URL) && (env.KV_REST_API_TOKEN || env.UPSTASH_REDIS_REST_TOKEN))

const handle = connector({
  store: storeFromEnvironment(),
  secret: env.SIGNING_SECRET,
  address: env.PUBLIC_ADDRESS,
})

// Online, memory is not shared between requests: without its database the
// connector says so instead of pairing Macs it will forget.
async function guarded(request) {
  const url = new URL(request.url)
  const path = url.searchParams.get('__path') ?? url.pathname
  if (!stored && !(path === '/' || path.startsWith('/.well-known/'))) {
    return new Response(JSON.stringify({ error: 'the connector\'s database is not set up yet' }), {
      status: 503, headers: { 'content-type': 'application/json' },
    })
  }
  return handle(request)
}

export const GET = guarded
export const POST = guarded
export const PUT = guarded
export const DELETE = guarded
