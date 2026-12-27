# Documents connector

Lets Claude on the claude.ai website, in the Claude apps and on a phone save a document's link to the Documents shelf on a Mac. Claude cannot reach anyone's Mac, so a saved link waits here until the Documents app collects it, and is then deleted. Only the link, title, project and type are kept, never a document's content.

It is a remote MCP server with the standard MCP sign-in (OAuth 2.1, PKCE, dynamic client registration). A person signs in by typing a pairing code that Documents shows on their Mac, so there are no accounts or passwords. Plain JavaScript, no packages.

## How a person connects

1. Documents → Settings → Connectors → Claude on the web and phone → Set Up. It shows an address and a code.
2. In Claude: Customize → Connectors → Add custom connector, name it Documents, paste the address.
3. Choose Connect and type the code.

If Claude later shows Documents as disconnected: Settings → Connectors → Reconnect gives a new code; choose Connect on Documents in Claude and type it. What is waiting is kept. Documents shows when Claude last used the connector, because Claude does not tell a connector when it is disconnected.

## Running it

- On this computer: `node local.mjs` (kept in memory; `DOCUMENTS_CONNECTOR=http://localhost:8787` points a test copy of Documents at it).
- Tests: `npm test`. The Swift side has a full round-trip test that runs with `DOCUMENTS_CONNECTOR_E2E=http://127.0.0.1:8787 swift test`.
- Online (Vercel, with this folder as the project's root):
  - `SIGNING_SECRET`: 32+ random characters. Changing it signs everyone out of Claude (their Macs stay paired).
  - A Redis database from Upstash (Vercel Marketplace), which sets `KV_REST_API_URL` and `KV_REST_API_TOKEN`.
  - `PUBLIC_ADDRESS`: the address it is served at, e.g. `https://connect.documents.davoranic.com`. The app's default is `WebConnector.usualAddress`.

## Addresses

| | |
|---|---|
| `/mcp` | the MCP server Claude talks to |
| `/.well-known/oauth-protected-resource`, `/.well-known/oauth-authorization-server` | sign-in discovery |
| `/register`, `/authorize`, `/token` | the sign-in |
| `/device/pair`, `/device/status`, `/device/inbox`, `/device/inbox/collected`, `/device/projects`, `DELETE /device` | the Mac's side |
