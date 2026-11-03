# review-site

Small Rust HTTP server (tiny_http + rusqlite bundled + serde_json, no async). It serves review pages (static HTML and JSON stored in SQLite) and a per-page document store to one user on a loopback or private address. The browser page and a Ruby CLI write documents; the page polls a change feed.

## Run

```
review-site --bind <ip:port> --db <path> --allow-host <host[:port]> [--allow-host ...] [--threads N] [--idle-exit SECS]
```

- `--threads` defaults to 1 (measured 2026-11-03: 7.5 MB RSS vs 18.7 MB on four, no slower). `--idle-exit SECS` exits 0 after that long without a request (checked every 0.5 s; a request resets it); omitted, the server never exits on its own.

- Exits 2 on bad usage or an unspecified bind IP (0.0.0.0, ::). Loopback and specific IPs are fine.
- SQLite in WAL mode, busy_timeout 5000, one connection per worker thread (default 1); the workers share one `tiny_http::Server` and loop on `recv()`.

## Keys

- Page key `<owner>/<repo>/<n>`: owner and repo `[A-Za-z0-9_.-]{1,100}` (not `.` or `..`), n `[0-9]{1,9}`.
- Collection and doc id `[A-Za-z0-9_-]{1,100}`. File paths `[A-Za-z0-9_.-]{1,100}`.
- Anything else: 400 `bad_key`. Path segments are never percent-decoded.

## API (prefix `/api/<owner>/<repo>/<n>`)

Errors: `{"error":{"code","message","index"?,"current"?}}`; `index` only on write ops, `current` only on `version_conflict`.

- `GET /page`: 200 `{key, created, files}` or 404 `not_found`. This is the "page exists" check.
- `PUT /page` `{"files":{path:text},"replace":false}`: must include `index.html`. 201 on create, 200 on replace, 409 `exists` if present and not replace. Replace swaps all files atomically; docs are untouched.
- `GET /docs?collection=c`: `{"docs":[{id,data,version}],"seq"}` sorted by id. Without `collection`, all docs with a `collection` field, sorted by collection then id. `seq` is the page's last change seq (0 if none): a client polls `/changes` from it, so a fresh load never replays history.
- `GET /doc/<c>/<id>`: `{id,data,version}` or 404.
- `POST /write` `{"ops":[{op,collection,id,data?,if_version?}]}`: one transaction; the first failing op aborts everything and its error carries `index`. A missing page is 404 `no_page`.
  - `set` replaces (creates if missing); `update` shallow-merges, 404 `not_found` if missing; `create` 409 `exists` if present; `delete` 404 `not_found` if missing.
  - `if_version`: must equal the current version (missing doc = 0), else 409 `version_conflict` with `current`.
  - Versions: created doc is 1, every write bumps by 1. A delete records a tombstone at previous version + 1; recreating after a delete restarts at 1.
  - Success: `{"results":[{collection,id,version,deleted}],"seq":<last change seq>}`.
- `GET /changes?since=<seq>`: `{"seq","changes":[{seq,collection,id,deleted,version,data?}]}` for this page, ascending, at most 1000. `seq` is the last returned seq (or `since` if none); re-poll from it. `data` is the current doc data, omitted for tombstones and for rows whose doc was since deleted.

## Settings (server-wide, not per page)

- `GET /api/settings`: `{"settings":{repro_on_request,repro_attempts,repro_eager},"version","defaults"}`. Version 0 and the defaults (true, 2, false) until the first write.
- `PUT /api/settings` `{"settings":{...all three keys...},"if_version"?}`: the whole doc is required. Unknown keys, a missing key, a non-boolean flag, or `repro_attempts` outside the integers 1-5 is 400 `bad_settings` and nothing is stored. A stale `if_version` is 409 `version_conflict` with `current`. Same Host/Origin/header checks as every write. Success: `{"settings","version"}`.
- `GET /settings`: a small HTML page (JS `fetch`, sends the JSON type and `X-Review-Site: 1`, saves with `if_version`, reloads on a conflict). Linked from the dashboard. One row in the `settings` table (`id=1`), created lazily; the table is added by `CREATE TABLE IF NOT EXISTS` at start, so an old db upgrades in place.

## Static pages

- `GET /r/<o>/<r>/<n>` 301 to the same path plus `/`. `/r/.../<n>/` serves `index.html`; `/r/.../<n>/<path>` serves that file. Content-Type by extension (html, json, js, css, svg, png, else octet-stream). Missing: 404.
- `GET /`: server-rendered dashboard (no JS): one row per page that has a `review/meta` doc, open PRs first then newest `built_at`. Shows title, author, `github/snapshot` `pr_state`, non-dropped finding count, pending-review comment count, and "head moved" when `meta.pr.head_sha` differs from the snapshot's. All GitHub-sourced text is HTML-escaped. Below the PRs, any page without `review/meta` that has a `dashboard/entry` doc is listed (nothing else about a page is read): `section` (an `<h2>`, default "Other pages"), `group` (an `<h3>` inside it), `title`, `subtitle`, `status` and `link` (shown only when it starts with `http://` or `https://`). Sections and groups sort newest first, entries by page creation time. A page with no `dashboard/entry` is not listed.
- `GET /healthz`: 200 `ok`. Everything else 404.

## Request protection and why

A review page open in the user's browser must not be able to write: findings get posted to GitHub as the user. So every request is checked before routing:

- `Host` must exactly equal an `--allow-host` value, else 403 `bad_host` (DNS-rebinding guard).
- PUT and POST need `Content-Type: application/json` (parameters allowed) and `X-Review-Site: 1`; a cross-site form or a simple CORS request cannot set both without a preflight. A present `Origin` must be `http://` or `https://` plus an allowed host. Failure: 403 `bad_request_origin`.
- No `Access-Control-Allow-*` headers are ever sent, so preflights fail; OPTIONS gets 405.
- Bodies over 20 MB: 413. All responses carry `Cache-Control: no-store`.

## Build and test

`cargo build --release` builds the binary; `cargo test` runs the integration tests, which spawn the binary on a free loopback port with a temp db. Known harness flake, about 2 runs in 65: parallel tests can pick the same free port between probe and bind, so one test fails to connect. Re-run before suspecting the server; 3000 live requests against an installed binary had no failures.

All state is one SQLite file (WAL mode). Back it up with SQLite's online backup API, not a file copy while the server runs.
