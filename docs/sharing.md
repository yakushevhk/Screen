# Self-hosted sharing and preset sync

Open Studio Native supports two open sharing paths.

## Local-network sharing

The app and MCP server can serve an exported file through an embedded Network.framework HTTP server. Links work while the app/MCP process remains open and are intended for trusted local networks.

## Self-hosted server

`Scripts/share_server.py` is a dependency-free Python server for internet/shared-team use.

```bash
export OPENSTUDIO_SHARE_TOKEN='choose-a-long-random-token'
python3 Scripts/share_server.py \
  --host 0.0.0.0 \
  --port 8787 \
  --root "$HOME/OpenStudioShare" \
  --token "$OPENSTUDIO_SHARE_TOKEN"
```

For internet exposure, put it behind HTTPS (Caddy, nginx, Tailscale Funnel, or another reverse proxy). Do not expose a tokenless instance publicly.

Endpoints:

- `PUT /upload/<filename>` with `Authorization: Bearer <token>` — upload a file
- `GET /f/<id>/<filename>` — download a shared file without authentication
- `PUT /api/presets` with bearer token — replace team/custom preset JSON
- `GET /api/presets` with bearer token — download team/custom preset JSON

## App configuration

1. Open the Export inspector.
2. Enter the server URL, for example `https://share.example.com` or `http://127.0.0.1:8787`.
3. Click **Set token**. The token is stored in macOS Keychain, not in project files.
4. Use **Copy share link** after export, or the custom-preset menu's push/pull actions.

## MCP configuration

Either pass `serverURL`/`token` per call or set:

```bash
export OPENSTUDIO_SHARE_SERVER='http://127.0.0.1:8787'
export OPENSTUDIO_SHARE_TOKEN='choose-a-long-random-token'
```

Useful tools:

- `share_create_link`
- `project_export_link`
- `preset_sync` with `direction: "push"` or `"pull"`

## Security notes

- Shared file URLs are capability URLs: anyone with the full random URL can download that file.
- The server does not provide directory listing or traversal.
- Preset API access requires the bearer token when configured.
- For production use, add HTTPS, rate limiting and disk quotas at the reverse-proxy/system level.
