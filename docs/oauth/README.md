# KODA OAuth client metadata (CIMD)

`koda-client-metadata.json` is KODA's Client ID Metadata Document. Vercel's
remote MCP server (`https://mcp.vercel.com`) only accepts approved clients
or clients that publish a CIMD: a JSON file on the client's own HTTPS URL,
used as the OAuth `client_id` (with PKCE S256).

## To publish (owner step)

1. Serve this file at a stable HTTPS URL the owner controls, e.g. GitHub
   Pages for this repo:
   `https://mazharmnzoor4227-beep.github.io/koda-app/oauth/koda-client-metadata.json`
2. The JSON's own `client_id` field must be exactly that URL.
3. Point `kodaCimdClientId` in `app/lib/connectors/remote_connectors.dart`
   at that URL and set `kodaCimdIsPlaceholder = false`.
4. `redirect_uris` must match the callback the engine's OAuth flow actually
   uses. The engine runs the OAuth flow host-side; its exact loopback
   callback is not in this repo, so confirm it on the first real Vercel
   authorize attempt and adjust `redirect_uris` here if Vercel rejects the
   redirect. Until the document is published at the URL above, Vercel may
   reject the client — the app reports that error honestly and never shows
   a fake Connected state.
