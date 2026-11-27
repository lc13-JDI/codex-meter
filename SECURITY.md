# Security Policy

## Reporting a vulnerability

If you discover a security issue, please report it directly and privately.

Before disclosure, please include:

- A short description of the issue
- Steps to reproduce (if applicable)
- Version/build you tested on
- Potential impact

Please avoid posting sensitive security details in public issues until we can review it.

## Scope

Offline diagnostics can read local quota headers and session logs in:

- `~/.codex/logs_2.sqlite` (including WAL)
- `~/.codex/sessions`
- `~/.codex/archived_sessions`

Production checks call the official read-only `account/rateLimits/read` method through the installed Codex app-server every five minutes, on startup/wake, and on panel-open/manual refresh. Voice reuses recent results before requesting a new read. Authentication stays with Codex; Meter does not read auth files or retain tokens. Queries have bounded timeouts and discard unrelated responses and server diagnostics.

It does not collect or upload prompt content, replies, or auth credentials.
