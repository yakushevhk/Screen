# Sharing, direct-upload destinations and preset sync

Open Studio Native supports three open sharing paths. They are complementary: use local links for quick network handoff, the self-hosted server for a team/public instance, and direct-share destinations for upload workflows owned by another service.

## 1. Local-network sharing

The app and MCP server can serve an exported file through an embedded Network.framework HTTP server. Links work while the app/MCP process remains open and are intended for trusted local networks.

Use **Export inspector → Copy share link** when no self-hosted server is configured.

## 2. Self-hosted server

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

### App configuration

1. Open the Export inspector.
2. Enter the server URL, for example `https://share.example.com` or `http://127.0.0.1:8787`.
3. Click **Set token**. The token is stored in macOS Keychain, not in project files.
4. Use **Copy share link** after export, or the custom-preset menu's push/pull actions.

### MCP configuration

Either pass `serverURL`/`token` per call or set:

```bash
export OPENSTUDIO_SHARE_SERVER='http://127.0.0.1:8787'
export OPENSTUDIO_SHARE_TOKEN='choose-a-long-random-token'
```

Useful tools:

- `share_create_link`
- `project_export_link`
- `preset_sync` with `direction: "push"` or `"pull"`

## 3. Direct-share destinations

Direct-share destinations are user-level upload integrations. They are deliberately **not** stored in `.openstudio` project packages, because projects may be shared or committed while upload endpoints/credentials must remain local.

### Multipart webhook destinations

A webhook destination stores non-secret configuration in Application Support:

- destination name
- HTTP/HTTPS endpoint
- multipart file field name (default `file`)
- response URL JSON path (default `url`, dot paths such as `result.url` supported)
- optional extra headers
- enabled state

The upload body is standard `multipart/form-data` and contains a `filename` text part plus the exported bytes in the configured file field.

If the endpoint needs a bearer token, configure it through the app token prompt or the MCP `token` argument. The token is stored only in macOS Keychain under a destination-specific account. It is never written into project files or the destination JSON.

MCP example:

```python
client.tool("share_destination_configure", {
    "name": "Team CDN",
    "url": "https://uploads.example.com/video",
    "fileField": "file",
    "responseURLPath": "result.url",
    "headers": {"X-Team": "video-pipeline"},
    "token": "secret-token"
})
result = client.tool("share_upload_destination", {
    "mediaPath": "/tmp/demo.mp4",
    "destination": "Team CDN"
})
```

Management tools:

- `share_destination_list` — list webhook destinations and discovered plugins
- `share_destination_configure` — create/update a destination; `clearToken` removes a stored token
- `share_destination_remove` — remove destination JSON and keychain token
- `share_upload_destination` — upload a media file by destination name/UUID or plugin name

### Executable upload plugins

Executable plugins live in:

```text
~/Library/Application Support/OpenStudioNative/SharePlugins
```

or in `OPENSTUDIO_SHARE_PLUGINS` when automation needs an isolated plugin directory.

A plugin must already have executable permissions. Open Studio does not install or trust plugins automatically. It invokes the executable as:

```bash
plugin-path /path/to/exported-video.mp4
```

Contract:

- exit `0` for success
- print the resulting `http://` or `https://` URL on any stdout line when available
- otherwise print a short human-readable success line
- print errors to stderr and exit non-zero on failure

The included `Scripts/share_plugins/local_copy.py` is a working example. It copies the file into `OPENSTUDIO_PLUGIN_OUTPUT` or `~/OpenStudioPluginShares` and prints a file URL. Real plugins can upload to S3, a CDN, a CMS, a object-storage signed URL, or an internal automation service in any language.

Security boundary: plugins are arbitrary local executables. Install only plugins you trust, keep credentials in the plugin's own secure configuration/keychain integration, and never commit tokens into project files.

## Security notes

- Shared file URLs are capability URLs: anyone with the full random URL can download that file.
- The self-hosted server does not provide directory listing or traversal.
- Preset API access requires the bearer token when configured.
- For production self-hosted use, add HTTPS, rate limiting and disk quotas at the reverse-proxy/system level.
- Webhook destination bearer tokens are Keychain-only; destination JSON files are still local user configuration and should not be published.
