# review-site

Small Rust HTTP server (tiny_http + rusqlite bundled + serde_json, no async). It serves review pages (static HTML and JSON stored in SQLite) and a per-page document store to one user on a loopback or private address. The browser page and a Ruby CLI write documents; the page polls a change feed.

## Run

```
review-site --bind <ip:port> --db <path> --allow-host <host[:port]> [--allow-host ...] [--threads N] [--idle-exit SECS]
            [--backup-dir DIR] [--backup-keep N] [--no-backup]
            [--state-dir DIR] [--gh PATH] [--watch-interval SECS] [--round-settle SECS] [--watch-repo owner/name ...]
            [--sync-command JSON] [--round-status-command JSON] [--review-command JSON] [--round-command JSON]
```

- `--threads` defaults to 1 (measured 2026-11-03: 7.5 MB RSS vs 18.7 MB on four, no slower). `--idle-exit SECS` exits 0 after that long without a request (checked every 0.5 s; a request resets it); omitted, the server never exits on its own. It applies only while the `watch_on` setting is false (read when the idle check fires) and nothing is queued or running; with `watch_on` true (the default) the server stays up so it can keep watching.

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

- `GET /api/settings`: `{"settings":{repro_on_request,repro_attempts,repro_eager,watch_on,dispatch_on,dispatch_rounds,dispatch_reviews_per_day,dispatch_rounds_per_day},"version","defaults"}`. Version 0 and the defaults (true, 2, false, true, false, false, 5, 4) until the first write. A stored row is merged over the defaults on read, so a row written before a key existed still loads with that key's default.
- `PUT /api/settings` `{"settings":{...all six keys...},"if_version"?}`: the whole doc is required. Unknown keys, a missing key, a non-boolean flag, or `repro_attempts` outside the integers 1-5 is 400 `bad_settings` and nothing is stored. A stale `if_version` is 409 `version_conflict` with `current`. Same Host/Origin/header checks as every write. Success: `{"settings","version"}`.
- `GET /settings`: a small HTML page (JS `fetch`, sends the JSON type and `X-Review-Site: 1`, saves with `if_version`, reloads on a conflict). Linked from the dashboard. One row in the `settings` table (`id=1`), created lazily; the table is added by `CREATE TABLE IF NOT EXISTS` at start, so an old db upgrades in place. The page also shows, read-only and rendered server-side into a `<!--status-->` placeholder (no extra route): the last backup result, the last watch tick, and the last 20 dispatches.

## Backup

A thread makes an SQLite online backup (rusqlite `backup` feature) of the db to `<dir>/reviews-<UTC YYYYMMDDTHHMMSSZ>.sqlite3` at start when the newest backup file is older than 24 h (by mtime) or there is none, then every 24 h (when the newest is fresh, the first wait is the time left). The copy is written as `<name>.tmp`, switched to `journal_mode=DELETE`, checked with `PRAGMA integrity_check` (must be `ok`) and renamed; any failure removes the tmp file, leaves no backup and records the error. After a successful copy the oldest files matching exactly `reviews-<16 chars>.sqlite3` beyond `--backup-keep` (default 14, 1..=365) are deleted; no other file is touched. `--backup-dir` defaults to `<db dir>/backups`; `--no-backup` turns the thread off. The last result (at, file, ok, error) is the `backup_status` row (`id=1`).

## Watch and dispatch

Two background threads, off the request path, started in `src/watch.rs`. Commands come only from process arguments, never from the db or a request, and there is no HTTP route that starts a sync or a dispatch (a test posts and puts to plausible paths and expects 404/405).

Arguments: `--state-dir` (default: the db's directory), `--gh` (default `gh`), `--watch-interval SECS` (default 300, minimum 60), `--watch-repo owner/name` (repeatable), `--round-settle SECS` (default 1800, 0 = no wait, max 86400), and `--sync-command`, `--round-status-command`, `--review-command`, `--round-command`, each a JSON argv (non-empty array of strings, run without a shell). Placeholders replaced in every element: `{key}` (owner/repo/n), `{owner}`, `{repo}`, `{number}`, `{url}` (`https://github.com/owner/repo/pull/n`). A missing command disables that action and is logged once to stderr. `--watch-interval-ms N` is a test-only override that bypasses the 60 s minimum; the Ruby CLI never passes it. `--round-settle-ms N` is a test-only millisecond form of the settle. `--gh-timeout-ms N` is likewise test-only: it shortens the 60 s limit on each gh call.

Watch thread: an immediate tick, then one per interval; a tick is skipped while `watch_on` is false (read each tick). For every page key `owner/repo/n` it runs `gh api repos/{owner}/{repo}/pulls/{n}` and compares `updated_at` and `head.sha` with the `watch_seen` row. First sight stores and does nothing. A change runs the sync command inline (10 min timeout) and, when `dispatch_on` and `dispatch_rounds` are on and the pull request is open, marks the page round-pending (`watch_seen.round_pending_at`, unix ms, set to now on every change, so a later push moves it). On every tick, changed or not, a pending page whose last change is at least the settle old gets the round-status command: exit 0 enqueues a round and clears pending, 1 clears pending, anything else is recorded as could not check and stays pending. A closed pull request, or `dispatch_on`/`dispatch_rounds` off (or a missing round command), clears pending, so a change seen while rounds were off never fires later. The quiet period means several pushes in a row make one round; settle 0 checks in the same tick as the change. For each `--watch-repo` it runs `gh api -X GET search/issues -f q="is:pr is:open review-requested:@me repo:{owner}/{repo}" -f per_page=100`; every number with no page and no `dispatched_reviews` row is, when `dispatch_on` is on and a review command exists, recorded there and enqueued as a review (so it is dispatched once, and a pull request seen while `dispatch_on` was off is picked up when it is turned on). A gh or sync failure is logged, recorded in the `watch_status` row (`id=1`: at, ok, error; overwritten each tick) and does not stop the loop. Each gh call is killed after 60 s (error `gh ... timed out after 60s`). `watch_seen` also holds `state` and `last_checked_at`; a page whose stored state is not `open` is not polled again for 24 h (its `last_checked_at`), an open one every tick. The columns `state`, `last_checked_at` and `round_pending_at` are added at watch start with `ALTER TABLE ... ADD COLUMN` when `pragma_table_info` lacks them, so an old db upgrades (rows with no state are polled once). At the end of each tick, files in `<state>/dispatch/` ending in `.log` with an mtime older than 30 days are deleted, except a log named by an unfinished `dispatches` row; nothing else is touched.

Daily caps: settings `dispatch_reviews_per_day` (default 5) and `dispatch_rounds_per_day` (default 4), integers 0 to 50, 0 = no cap. Used today for a kind = `dispatches` rows of that kind that are finished and whose `started_at` has today's UTC date, plus jobs of that kind queued or running (a running job's row exists but is unfinished, so it is counted once, via the queue, and there is no gap between popping a job and writing its row). At the cap, a review is skipped before its `dispatched_reviews` row is written and nothing is enqueued, so a later tick takes it once the UTC day rolls over; a round skips the round-status call and leaves `round_pending_at` as it is, so it fires after the rollover. Neither is an error for `watch_status`. The settings page shows today's count per kind (all rows, running included) above the recent dispatches, with "cap reached" when a cap is hit.

Dispatcher: one worker thread, FIFO, dedup by (key, kind) while queued or running, so two dispatches never overlap. Per dispatch: the log `<state-dir>/dispatch/<UTC stamp>-<kind>-<owner>-<repo>-<n>.log` gets stdout and stderr, stdin is null, env adds `REVIEW_PAGE_UNATTENDED=1`; after the spawn `<state-dir>/reviews/<owner>/<repo>/<n>/live-run.json` `{"pid","kind","started_at"}` is written atomically (temp + rename) and removed when the child exits. Each dispatch is a `dispatches` row (key, kind, started_at, finished_at, exit_code, log, error); rows still unfinished at start are closed with an error. The sync and round-status runs log to the same directory but are not dispatches (no marker, no row).

Tables added by `CREATE TABLE IF NOT EXISTS`: `backup_status`, `watch_status`, `watch_seen`, `dispatched_reviews`, `dispatches`.

## Static pages

- `GET /r/<o>/<r>/<n>` 301 to the same path plus `/`. `/r/.../<n>/` serves `index.html`; `/r/.../<n>/<path>` serves that file. Content-Type by extension (html, json, js, css, svg, png, else octet-stream). Missing: 404.
- `GET /`: server-rendered dashboard (no JS), in the review page's tokens and Inter. Three queries, plus one `page_files` read per Ready row: every page that has a `review/meta` doc with the few meta and `github/snapshot` fields it shows, then every finding of those pages with its `gh` doc's state (JSON fields only, no bodies, no snapshot per finding), then every `viewed` doc id. `Outcome::bucket` sorts each finding into review / posted / parked / dropped / open, the page's `outcomeBucket` rule written again in Rust on the JSON values, with JS truthiness and strict equality (missing and `null` differ; someone else's GitHub comment and a candidate Claude ruled out are not counted); `test/fixtures/outcome.json` pins both sides, so a rule change is a fixture change first. Rows group by `DashRow::group`, first match wins: **Archived** (merged or closed, parked findings or not, or no longer asked to review: not my own PR, no submitted review of mine in the snapshot's `reviews`, no pending comments, and the watch's last `requested` list for the PR does not hold the snapshot's `viewer`; in a `<details class="archived">` "Archived · N"). Closed also counts when `watch_seen.state` is `closed` while the snapshot still says open, because only the watch polls every page; `watch_seen.requested` (JSON logins from the pull's `requested_reviewers`, NULL when unknown or a team was asked) is written by the same poll, and a NULL never archives, **Needs you** (open with the head moved since the review and not my own PR), **Your PRs** (`meta.pr.author` is the snapshot's `viewer`), **Ready to review** (the rest). Shown as Needs you, Ready to review, Your PRs, then Archived, each newest `built_at` first, invalid times last. A row is one link to `/r/<key>/`: an initial in a hue (aria-hidden; the author is visually hidden text), the title, "#n" plus "merged"/"closed" when closed, else the own-finding count (not for Ready) and the age (`now`, `Nm`, `Nh`, `Nd`); on the right a "N parked" chip (beats "New push"), a "New push" chip, or a chevron. Ready rows with own findings add one segment per finding (aria-hidden) and "n/m" with a visually hidden " decided". Ready rows then end in a `.ychip` eye with "k/n" and a visually hidden " commits read" (`.part` while partly read, `.full` at n/n, plain at 0), from `commits_read` over the page's `review-data.json` and its `viewed` ids: the page's `hash53`, `viewedId` (with the `@@` header normalization at JS multiline line starts) and `generated` written again in Rust, a commit counted when it has files `generated` does not match and read when all of them are viewed; no chip when no commit counts or there is no `review-data.json`. `test/fixtures/read.json` pins both sides the same way. When the snapshot's `pending_review.comment_count` is above 0 the meta line ends in a "N pending" chip (visually hidden " review comments"). The `li` holds the row link and, beside it (never inside: one link per row), a 40 px `.ghl` icon link to `meta.pr.url` labelled "#n on GitHub", left out unless the URL starts with `http://` or `https://`. All GitHub-sourced text is HTML-escaped. Below the PRs, any page without `review/meta` that has a `dashboard/entry` doc is listed (nothing else about a page is read): `section` (a `<details class="entries">` folded by default, its summary "section · N", default "Other pages"), `group` (an `<h3>` inside it), `title`, `subtitle`, `status` and `link` (shown only when it starts with `http://` or `https://`). Sections and groups sort newest first, entries by page creation time. A page with no `dashboard/entry` is not listed.
- `GET /?q=<text>`: one GET search form in the header (a visually hidden label, `type=search`; its own row below 600 px). `q` is form-decoded (`+` is a space, `%XX` bytes as lossy UTF-8) and trimmed; an empty one is no search. Rows match on a case-insensitive substring of the title, the author or "#number"; empty groups vanish, the Archived fold renders open, other pages are hidden, the box keeps the query and a Clear link goes back to `/`. Nothing matching shows "No reviews match “q”."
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
