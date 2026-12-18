// Remote MCP connectors KODA can connect with one tap: the service's own
// official MCP endpoint, OAuth sign-in on the service's official page, the
// grant kept by the Host (never a token typed in chat, never the owner's
// keys in the app). Connecting adds one custom MCP server row through the
// same machinery the Connectors page already uses; see connector_connect.dart.
//
// Endpoints verified live 2026-12-18: each answers an unauthenticated MCP
// `initialize` with HTTP 401 (OAuth-gated), which is the expected state
// before the user authorizes.

/// Client ID Metadata Document (CIMD) URL used as the OAuth `client_id`
/// for services that only accept approved clients or CIMD clients (Vercel).
///
/// PLACEHOLDER until the owner publishes `docs/oauth/koda-client-metadata.json`
/// on a stable HTTPS URL he controls (e.g. GitHub Pages for this repo) and
/// this constant is pointed at that exact URL. The metadata document's own
/// `client_id` field must be that same URL. Until then Vercel may reject
/// the client; the connect flow reports that error honestly instead of
/// faking a Connected state.
const String kodaCimdClientId = 'https://mazharmnzoor4227-beep.github.io/koda-app/oauth/koda-client-metadata.json';

/// Whether [kodaCimdClientId] is still the unpublished placeholder.
const bool kodaCimdIsPlaceholder = true;

enum RemoteConnector {
  cloudflare(
    id: 'cloudflare',
    title: 'Cloudflare',
    mcpUrl: 'https://mcp.cloudflare.com/mcp',
    mark: 'assets/connectors/cloudflare.png',
    reason: 'Connect to deploy this website live on your own Cloudflare account',
    blurb: 'Deploy websites and manage your Cloudflare account',
    // Least scope that still deploys: the OAuth page lets the user pick one
    // account; never request Full access by default. Empty scope lets
    // Cloudflare's own consent screen offer its scoped choices.
    scope: '',
  ),
  vercel(
    id: 'vercel',
    title: 'Vercel',
    mcpUrl: 'https://mcp.vercel.com',
    mark: 'assets/connectors/vercel.png',
    reason: 'Connect to deploy this website live on your own Vercel account',
    blurb: 'Deploy websites to your own Vercel account',
    scope: '',
    // Vercel accepts approved clients or CIMD clients only; KODA identifies
    // itself with its Client ID Metadata Document URL (PKCE S256 is done by
    // the Host's OAuth flow).
    clientId: kodaCimdClientId,
  ),
  github(
    id: 'github',
    title: 'GitHub',
    mcpUrl: 'https://api.githubcopilot.com/mcp/',
    mark: 'assets/connectors/github.png',
    reason: 'Connect so KODA can work with your GitHub repositories',
    blurb: 'Repositories, issues and pull requests',
    scope: '',
  ),
  notion(
    id: 'notion',
    title: 'Notion',
    mcpUrl: 'https://mcp.notion.com/mcp',
    mark: 'assets/connectors/notion.png',
    reason: 'Connect so KODA can read and write your Notion pages',
    blurb: 'Pages and databases in your Notion workspace',
    scope: '',
  ),
  supabase(
    id: 'supabase',
    title: 'Supabase',
    mcpUrl: 'https://mcp.supabase.com/mcp',
    mark: 'assets/connectors/supabase.png',
    reason: 'Connect so KODA can work with your Supabase projects',
    blurb: 'Database, auth and storage for your projects',
    scope: '',
  );

  const RemoteConnector({
    required this.id,
    required this.title,
    required this.mcpUrl,
    required this.mark,
    required this.reason,
    required this.blurb,
    required this.scope,
    this.clientId = '',
  });

  final String id;
  final String title;

  /// The service's official remote MCP endpoint (Streamable HTTP, OAuth).
  final String mcpUrl;

  /// The service's real mark, bundled under assets/connectors/.
  final String mark;

  /// One plain line on the in-chat connect card: why this is needed now.
  final String reason;

  /// One plain line on the Connectors page.
  final String blurb;

  /// OAuth scope to request; empty = the service's own consent defaults.
  final String scope;

  /// OAuth client_id when the service needs a named client (Vercel CIMD);
  /// empty = the Host registers/identifies itself the standard MCP way.
  final String clientId;

  /// The custom MCP server row's name on the Host.
  String get serverName => id;

  /// The Host account key its OAuth grant lives under.
  String get accountKey => 'mcp:$id';

  static RemoteConnector? byId(String id) => values.where((c) => c.id == id).firstOrNull;
}
