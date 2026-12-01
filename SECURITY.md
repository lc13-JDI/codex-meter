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

Production checks call the official read-only `account/rateLimits/read` method through the installed Codex app-server at the selected interval (1, 5, or 10 minutes, default 5), on startup or wake, when the panel opens, and on manual refresh. When voice is enabled, Meter speaks each fresh result from a successful check. Toggling voice and updating the local countdown do not make additional requests. Authentication stays with Codex. Meter does not read auth files or retain tokens. Queries have bounded timeouts and discard unrelated responses and server diagnostics.

It does not collect or upload prompt content, replies, or auth credentials.
