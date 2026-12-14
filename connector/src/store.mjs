// Where the connector keeps what it must remember between requests.
//
// It holds very little: which Mac a sign-in belongs to, the pairing codes
// waiting to be typed, and the links Claude saved that the Mac has not yet
// collected (title, link, project; never a document's content).
//
// Online it is a Redis database reached over its REST interface (Upstash,
// which Vercel offers); with none set up it is kept in memory, for running
// on one's own computer and for the tests.

/** A store kept in memory: gone when the program stops. */
export function memoryStore(now = () => Date.now()) {
  const values = new Map() // key -> { value, until }
  const hashes = new Map() // key -> Map(field -> value)
  const live = (key) => {
    const found = values.get(key)
    if (!found) return undefined
    if (found.until && found.until <= now()) {
      values.delete(key)
      return undefined
    }
    return found.value
  }
  return {
    async get(key) {
      return live(key) ?? null
    },
    /** Sets a value; with `onlyIfNew`, only when the key is not there. Says whether it was set. */
    async set(key, value, { seconds, onlyIfNew } = {}) {
      if (onlyIfNew && live(key) !== undefined) return false
      values.set(key, { value: String(value), until: seconds ? now() + seconds * 1000 : 0 })
      return true
    },
    async del(...keys) {
      for (const key of keys) {
        values.delete(key)
        hashes.delete(key)
      }
    },
    async hset(key, field, value) {
      if (!hashes.has(key)) hashes.set(key, new Map())
      hashes.get(key).set(field, String(value))
    },
    async hgetall(key) {
      return Object.fromEntries(hashes.get(key) ?? [])
    },
    async hdel(key, ...fields) {
      const hash = hashes.get(key)
      if (hash) for (const field of fields) hash.delete(field)
    },
    async hlen(key) {
      return hashes.get(key)?.size ?? 0
    },
  }
}

/** A Redis database reached over Upstash's REST interface. */
export function redisStore(url, token, fetcher = fetch) {
  async function run(...command) {
    const answer = await fetcher(url, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(command),
    })
    const body = await answer.json()
    if (!answer.ok || body.error) throw new Error(`storage: ${body.error ?? answer.status}`)
    return body.result
  }
  return {
    async get(key) {
      return (await run('GET', key)) ?? null
    },
    async set(key, value, { seconds, onlyIfNew } = {}) {
      const command = ['SET', key, String(value)]
      if (seconds) command.push('EX', String(seconds))
      if (onlyIfNew) command.push('NX')
      return (await run(...command)) === 'OK'
    },
    async del(...keys) {
      if (keys.length) await run('DEL', ...keys)
    },
    async hset(key, field, value) {
      await run('HSET', key, field, String(value))
    },
    async hgetall(key) {
      const flat = (await run('HGETALL', key)) ?? []
      if (!Array.isArray(flat)) return flat
      const out = {}
      for (let i = 0; i + 1 < flat.length; i += 2) out[flat[i]] = flat[i + 1]
      return out
    },
    async hdel(key, ...fields) {
      if (fields.length) await run('HDEL', key, ...fields)
    },
    async hlen(key) {
      return Number(await run('HLEN', key)) || 0
    },
  }
}

/** The store the settings name, or one in memory. */
export function storeFromEnvironment(env = process.env) {
  const url = env.KV_REST_API_URL || env.UPSTASH_REDIS_REST_URL
  const token = env.KV_REST_API_TOKEN || env.UPSTASH_REDIS_REST_TOKEN
  return url && token ? redisStore(url, token) : memoryStore()
}
