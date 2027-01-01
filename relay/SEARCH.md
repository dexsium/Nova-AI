# Nova Search Gateway

The five keyless providers are managed at the relay's HTTPS /admin page.
Host uses its existing relay authorization (never the administrator password)
to send a short public web query to /api/nova/search. Local search providers
remain independent. GitHub searches public repositories; Stack Exchange
searches Stack Overflow; both are selected for technical requests. You.com
and Keenable use Streamable HTTP MCP. Tavily is a fallback. No API keys required
for the configured free modes; provider quotas or availability may change.

Admin: the loopback-only relay.admin service on port 8791 must be placed behind
a TLS reverse proxy with HTTP Basic authentication on every /admin path.
Do not expose port 8791 to the Internet. Proxy /api/nova/ to the same loopback
service without administrator credentials; Host bearer authorization is validated.
Pass --hosts the existing relay hosts.json, --state a writable private JSON
file location, and --domain the public hostname. An authenticated POST to
/admin/settings also requires the matching HTTPS Origin. Disable access logs
for admin and API routes. Store administrator password as a salted password hash
outside the source repository. Protect the reverse proxy configuration.

The dashboard lists paired device names/IDs reported by authenticated Host
every 30 seconds; active means a successful authenticated relayed request in
the last two minutes, not elapsed connection presence. Names and status are
held in memory; no token, invitation, chat or conversation is included.
Search status/counters are in-memory; enabled settings are persisted.
Host needs the updated host/internet.py, relay/search_client.py and
relay/wss_host.py, then a restart. No iOS change or re-pairing necessary.
