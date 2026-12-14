// Runs the connector on this computer, kept in memory: node local.mjs [port]
import { createServer } from 'node:http'
import { randomBytes } from 'node:crypto'
import { connector } from './src/app.mjs'
import { memoryStore } from './src/store.mjs'

const port = Number(process.argv[2] ?? process.env.PORT ?? 8787)
const handle = connector({
  store: memoryStore(),
  secret: process.env.SIGNING_SECRET ?? randomBytes(32).toString('hex'),
  address: process.env.PUBLIC_ADDRESS ?? `http://localhost:${port}`,
})

createServer(async (req, res) => {
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  const request = new Request(`http://localhost:${port}${req.url}`, {
    method: req.method,
    headers: req.headers,
    body: ['GET', 'HEAD'].includes(req.method) ? undefined : Buffer.concat(chunks),
  })
  const response = await handle(request)
  res.writeHead(response.status, Object.fromEntries(response.headers))
  res.end(Buffer.from(await response.arrayBuffer()))
}).listen(port, '127.0.0.1', () => console.log(`Documents connector on http://localhost:${port}`))
