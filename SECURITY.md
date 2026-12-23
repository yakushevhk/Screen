# Security policy

## Reporting

Please do not open public issues for vulnerabilities. Use GitHub's private vulnerability reporting flow: [report a vulnerability](https://github.com/yakushevhk/Screen/security/advisories/new). The maintainer can then triage privately, collaborate on a fix and publish a coordinated security advisory when appropriate.

## Scope

Security-sensitive areas include:

- screen recording and Input Monitoring permissions
- cursor/keyboard event capture
- sensitive-data detection/masking
- local/self-hosted HTTP sharing
- share-server bearer tokens and macOS Keychain storage
- project/package path handling
- MCP automation exposure

## Notes for users

- MCP mode is intended for trusted local agents. Do not expose the stdio server to untrusted processes.
- Self-hosted share URLs are capability URLs. Anyone with the full random URL can download that file.
- Always configure a strong token before exposing `Scripts/share_server.py` beyond localhost.
- Put the share server behind HTTPS and rate limiting for internet use.
- Review `.openstudio` packages before sharing; they intentionally contain copied media and interaction metadata.
