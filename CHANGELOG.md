# Changelog

## [Unreleased]

### Added
- Explicit panel-open/manual refresh now calls the official account/rateLimits/read API through the local Codex app-server, with bounded process lifetime, progress, and safe failure messages. Official quota queries also run every five minutes and on startup/wake; diagnostics remain local.
- Adaptive single-weekly, single-5-hour, and dual-window layouts, with explicit Plus / Pro / Pro Lite plan badges.
- Added a persistent menu bar display choice between compact percentage-only and percentage-with-reset-time modes.
- Initial open-source hardening pass for project metadata.
- Added contribution and security docs (`CONTRIBUTING.md`, `SECURITY.md`).
- Added a standalone `CodexMeterCore` library with deterministic parser, selection, cache, failure-resolution, scheduling, and integration tests based only on synthetic data.
- Added opt-in aggregate runtime diagnostics for validating refresh scheduling, source reads, SQLite queries, and cache behavior without recording log contents or paths.
- Added explicit quota-record validation, isolated production/diagnostics/test caches, cross-day reset formatting, and stable accessibility identifiers for menu bar controls.

### Changed
- Automatic official queries now keep a five-minute interval, including after unchanged results or failures; manual refresh remains immediate.
- Recent quota stays normal after one failed query. Two consecutive failures or more than 15 minutes without a new observation mark it stale, and success clears failures. Display-clock aging handles long gaps without re-reading sources.
- Filesystem signatures bypass cached URL resource values, so appended or replaced logs invalidate cached records without restarting.
- Historical log reads no longer turn old quota data fresh; recent official results survive background reads of older logs.
- Opening the menu bar panel checks for current quota; manual requests made during a refresh merge into one immediate follow-up read.
- Quota parsing uses window duration rather than primary/secondary position; missing windows are supported without accepting malformed windows.
- Menu bar, popover, accessibility, alerts, and speech follow the available primary display quota; single-window popovers shrink to hide the secondary row.
- Version 3 snapshot caches preserve optional windows and plan metadata while reading legacy and version 2 dual-window caches.
- Added a thinner weekly quota progress bar and rebalanced primary and weekly quota typography in the popover.
- Removed mock quota fallback so the app now prefers real local session-derived quotas.
- SQLite quota headers and JSONL session logs are selected together by the newest valid source timestamp, including WAL-aware file signatures. Reset estimate drift and older high usage no longer pin stale values.
- UI data time now reflects the source record timestamp, with file modification time used only as a fallback.
- Refresh failures retain the last successful snapshot and distinguish fresh, stale, expired, and unavailable states.
- Successful snapshots use a versioned persistent cache with legacy timestamp migration; unchanged source files use an in-process structured-record cache.
- Refresh scheduling now coalesces startup, scheduled, manual, wake, and voice requests, using fixed five-minute official checks.
- Menu bar now displays unavailable state when no quota record is available and preserves compact freshness-aware text for stale or expired data.
- SQLite now evaluates recent aggregate records and falls back past corrupt or invalid rows instead of allowing one bad record to hide valid quota data.
- Refresh scheduling now distinguishes source access from a structured quota fingerprint, so irrelevant WAL or JSONL activity remains distinguishable from real quota changes.
- Runtime diagnostics are disabled with a true no-op in production and, when enabled, emit at most one aggregate `/tmp` snapshot per refresh on a utility queue.
- Reset times now include tomorrow/date/year context, while display-only minute ticks remain independent from quota providers.

## [0.1.0] - 2026-07-09

- Initial release scaffold with 5-hour and weekly quota meter, menu bar status text, and popover panel.
- Local-only inference from `.codex/sessions` logs.
- Optional periodic voice broadcast and low-quota notifications.
- DMG packaging script.
