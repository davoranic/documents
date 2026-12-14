// Vercel's entry: every address is sent here (see vercel.json).
import { connector } from '../src/app.mjs'
import { storeFromEnvironment } from '../src/store.mjs'

const handle = connector({
  store: storeFromEnvironment(),
  secret: process.env.SIGNING_SECRET,
  address: process.env.PUBLIC_ADDRESS,
})

export const GET = handle
export const POST = handle
export const PUT = handle
export const DELETE = handle
