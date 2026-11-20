---
name: review-page
description: Publish the findings of a pull request review as a private page where the reviewer edits them, asks about any line and builds the GitHub review, then sync the page with GitHub. Use when asked to publish the review, open the review page, sync the review, post the review, or answer the questions asked on the review page.
license: MIT
---

# Review page

The page is the reviewer's, GitHub is the truth, and Claude only moves between them. The CLI is `review-page` (the plugin's `bin/`, Ruby 3.4+, `gh` signed in). It talks to a small local server that holds the page; with no `site_url` configured it starts one on `127.0.0.1` by itself, which keeps running while it watches the pages' pull requests (the default) and with `watch_on` off stops after 15 idle minutes. Exit codes: 0 ok, 1 refused (the message says what to fix), 2 usage, 3 could not check (GitHub or the server is unreachable), 4 blocked until setup or an upgrade is done (see Before anything else). Quote an exit 3, never treat it as a pass.

A page's key is `<owner>/<repo>/<number>`. Each review has a state directory, `$XDG_STATE_HOME/framework-review-page/reviews/<owner>/<repo>/<number>/` (`~/.local/state` by default), that `build` and `publish` use unless told otherwise; it holds `build/` and the `url` that `publish` writes. `findings.json` can live anywhere outside the repository.

## Before anything else

Once per session, before any other `review-page` command, run `review-page setup status`. It prints `nothing due`, or one or more of:

- **setup due**: nobody has set the plugin up for this user. Before their task, run Guided setup with them; it ends with `review-page setup done`. Everything has a default, so if they would rather skip it, run `review-page setup done` and carry on.
- **upgrade due**: the plugin was set up at an older version, and later versions added the keys or settings it lists. Ask about only those, one at a time the way Guided setup does, write the answers, then run `review-page setup done`. Ask even about an item that looks irrelevant to how they work today: say why it may not matter and that its default stands if they skip it, and let them decide.
- **update available**: a newer version of the plugin is published. Tell the user once, with the commands it prints, and carry on with the installed version.

Until setup or an upgrade is done, every other command except `setup`, `config`, `settings`, `serve`, `status` and `hook` exits 4 with `review-page: blocked:` and the same list. Stop the task, answer the list with the user, run `review-page setup done`, then start the task again. Never set `REVIEW_PAGE_UNATTENDED` yourself to get past it.

In an unattended run (`REVIEW_PAGE_UNATTENDED=1`, such as a dispatched review) nothing is blocked and you never ask: say in the final output what is due and carry on. If `setup status` itself fails, say so and carry on.

## The model

- Each finding has a **decision** that the page sets: `open`, `approved` (goes into the reviewer's pending review), `post_now` (a single public comment) or `dropped`. `gh/<id>` holds what GitHub has for it (`none`, `pending`, `posted`). `sync` makes GitHub match the decisions and never touches a comment that is already posted.
- A **parked** finding (`parked: true`) is treated as `open` by sync: it is never added or posted and its pending comment is removed, but its decision and text stay for a later review. A **finalized** finding (`finalized: true`) is locked: the page stops editing its text and Claude never rewrites it.
- **Private** actions (adding to, editing in, or removing from the reviewer's pending review) only touch a review that nobody else can see, so `sync --apply private` runs them without asking.
- **Public** actions (`post_single`, `submit_review`, and a repro publish when an extension provides one) run only with `--apply public --confirm <hash>`, and only after the reviewer says to go in chat for the exact text `sync` printed. A click on the page is never that sign-off. The one exception is a repository with `repro.publish.auto` on, where `repro upload` publishes reproduced repros without a go (see "Publishing reproductions").
- Comments already on the PR, the reviewer's own or anyone else's, are imported. The reviewer can drop (`decision: dropped`, `dropped_at`) or resolve (`resolved: true`, `resolved_at`) someone else's comment on the page; either only files it under handled in the sidebar, and sync never writes either to GitHub. Sync records `resolved` and `resolved_at` on a comment's `gh` doc when its thread is resolved on GitHub, which files it under handled too. A reply from someone else newer than the drop, the resolve, the reviewer's own last message or `seen_at` ("Back to handled") brings the comment, or a posted finding of the reviewer's, back to the top of the sidebar. The reviewer may also submit the pending review on GitHub; the next sync marks it posted.
- The page cannot read GitHub. "Live" means the last sync.

## Publish (once per PR)

1. Get the findings from whatever review you ran (a code review of the whole diff, a commit-by-commit pass, or both). One entry per issue; mark it `verified` only if you checked it against the code.
   When the PR body has a `**Where this fits:**` line, read it (and the ticket's layer file `~/memories/repo/worktree-plans/marketplace/<ticket>/plan-layers.md`, when it exists) and classify each finding per the commit-by-commit-review skill's "Layered PRs" section where that skill is installed (layered-delivery skill for the layer model; without it, a finding that matches what the line says is still left out is deferred): a finding deferred to a later layer gets tag `deferred` and `deferred_to`.
2. Write `findings.json`:

   ```json
   {
     "pr": { "repo": "owner/name", "number": 123 },
     "commits": [{ "sha": "<full sha>", "verdict": "one line on the commit" }],
     "findings": [{
       "id": "f1",
       "commit": "<full sha of the PR commit that last touched the line>",
       "label": "issue",
       "tag": "blocking",
       "confidence": "verified",
       "file": "app/models/order.rb",
       "line": 42,
       "subject": "One line naming the problem",
       "discussion": "What is wrong, how it fails, and why it matters.",
       "impact": "What it costs if the PR ships as is, and who it hurts.",
       "behavior_claim": true,
       "reproduction_steps": "Optional: steps on the PR's review app (see \"Reproduction steps\"): setup, numbered actions with full review-app links, what you see, what you should see.",
       "suggestion": "Optional prose.",
       "suggestion_code": "Optional: the full replacement line(s), rendered as a GitHub suggestion block."
     }],
     "dropped": [{ "subject": "Something considered and rejected", "reason": "why" }]
   }
   ```

   Labels: `issue suggestion nitpick question thought praise chore commit`. Tags: `blocking non-blocking if-minor deferred` (`deferred` takes an optional string `deferred_to`, for example `layer 3 (S2)`, and only on that tag). Confidence: `verified plausible reproduced not_reproduced` (the last two come from a repro, see Reproduce findings). `id` matches `[a-z0-9-]+` and is unique. `commit` is the PR commit that last touched `file:line` (`git blame`), and `line` is a line of the PR's head. `build` maps it onto `commit`'s version of the file (the page and sync read a finding's line there), so a later commit that inserted lines above it does not move the finding; fix a line afterwards with `review-page findings edit <key> <id> --line <head line>`.
   `impact` is required on every finding except `praise`: what it costs if the PR ships as is and who is affected (a customer charged twice at checkout; the next developer misreads X). It is shown and edited only on the page and is never posted to GitHub.
   `behavior_claim` is required on every finding, praise included: `true` when the finding claims what the code does when it runs (an error, a wrong value, a regression, a race, a query count, a security hole), `false` for naming, structure, design, style, docs, test shape and questions. `reproduction_steps` is an optional string of manual steps to see the behaviour: preconditions, numbered actions, what you see, what you should see. Both are shown and edited only on the page and are never posted to GitHub.
   From a code review that reports findings as JSON (`file`, `line`, `short_summary`, `summary`, `failure_scenario`, `category`, `verdict`), write that report to a file and run `review-page findings from-code-review --input report.json --repo owner/name --pr 123 --out findings.json [--tag blocking|non-blocking|if-minor]`. `CONFIRMED` becomes `verified`, anything else `plausible`; a correctness or security category is an `issue`, other categories a `suggestion`. Each finding's `commit` is found by `git blame` in the current checkout (run it at the PR head), falling back to the last PR commit that touched the file. Set `tag` per finding yourself afterwards; the flag only sets the default. A review skill of your own only has to produce the `findings.json` above.
3. `review-page build --findings findings.json` (writes to the state directory's `build/`; `--out <dir>` picks another place). Exit 1 lists the schema problems, or a finding that names something the repository itself never mentions but that appears in the configured terms file: reword it. Re-run until it is clean.
4. `review-page publish --key <owner>/<repo>/<number>` (or `--dir <dir>` holding a `build/`) uploads the page, seeds the findings, runs one sync so the reviewer's pending review and the PR's comments come in, writes `url` and prints the link. It refuses when the PR already has a page. If the first sync fails (for example `gh` is not signed in), the page is still created and the error names the `sync --key ... --apply private` to run once it is fixed; a second `publish` would refuse. Give the reviewer the link.

`review-page status <ref> [--json]` prints what is known about one review: its state directory, link, the head the page was built at, the checkout it came from, any live run (pid, kind, whether it is still alive) and whether the page exists on the server. `<ref>` is `owner/repo/number`, a pull request URL or a bare number (the current repository). It exits 0 whenever it could check; an unreachable server is exit 3. `review-page list [--json]` lists every review in the state directory without asking the server.

Replacing a page after the author pushes: ask first, then rebuild into a fresh directory with `build --findings findings.json --out build2/ --previous build/review-data.json` and run `publish --dir <dir> --replace`. The reviewer's findings and decisions stay; only the page's metadata is rewritten, missing docs are created, and findings on commits a force-push removed are kept. The sidebar lists only the pull request's current commits; whatever still points at a removed commit (a finding that could not move, a question thread, a repro) is listed below them under "On rewritten commits", and its old diff still opens. `--replace` drops every removed commit nothing on the page refers to any more, from the published data and from `<dir>/build/review-data.json`, so the next `--previous` carries only those. `--no-sync` skips the sync that follows. It also re-anchors a finding doc an older plugin saved on the wrong line of its commit, from the rebuilt page's line (never a dropped, finalized, GitHub, `--line`-edited, pending or posted one), and prints one line for each. After `publish --dir <dir> --replace`, run `review-page findings reanchor --key <key>` (try `--dry-run` first) to move the findings, imported GitHub comments included, onto the new head's commits; a line that changed goes to its nearest surviving line. It changes only the page, and never moves dropped, finalized or pending findings. It then drops from the page's data the removed commits nothing on the page refers to any more; `--dry-run` only says how many it would drop.

## Review a PR end to end

`/framework-review-page:review <owner/repo/n | PR URL | n> [--static]` runs the whole procedure: `checkout up`, each skill in `review.skills` against the PR, `findings from-code-review` or the skill's own findings, `findings merge` and `combine`, a head check that drops findings a later commit fixed and marks the ones still true at the head, `findings link` to turn the code they name into GitHub links, `build`, `publish --key` (create-only, it stops when a page exists), repros only when `repro_eager` is on and `--static` was not given, `findings check` until no finding lacks a reproduction, `checkout finish` for an `auto` checkout, and a last line `REPROS=<reproduced>/<attempted> INCOMPLETE=<n>`. It is the same interactively and headless and posts nothing to GitHub.

- `review-page checkout up <ref>` prints the directory of a checkout of the PR head and records it in the state directory's `checkout.json`; run it again at the same head and it prints the same directory. With `review.checkout` `auto` it fetches `pull/<n>/head` into your local checkout of the repository (run it inside that checkout) and adds a detached worktree under the state directory. With `command` it runs `review.checkout_command` and takes the last line of its stdout. `checkout finish <ref>` removes the worktree, or runs `review.finish_command` and forgets the checkout once its directory is gone.
- `review-page findings merge --out findings.json a.json b.json ...` joins the findings of several files for the same PR, drops exact duplicates (same file, line and subject), renumbers the ids `f1..fN` and checks the schema.
- `review-page findings merge --out findings.json --candidates candidates.json --source <skill>=<file>...` stamps every finding of a `--source` file with `found_by: ["<skill>"]` (bare files are still accepted and add none; a duplicate that is dropped hands its `found_by` to the finding kept). `--candidates` writes a JSON array of groups of finding ids (after renumbering) with the same file and commit, lines within 3 of each other, and at least two different `found_by` skills; `[]` when there are none.
- `review-page findings link --findings findings.json --out findings.json --key <key> [--report links.json]` turns code references in each finding's discussion, suggestion, reproduction steps and impact into GitHub permalinks: paths (`spree/admin/x/_form.html.erb:64`, `player_controller.js lines 23-25`) and constants in backticks or with `::`, gem constants included (at the version `Gemfile.lock` pins). It reads the review's checkout (`checkout up` first) and links only what resolves to exactly one file; line numbers are linked only when the file is the same at the finding's commit and the head. Anything else stays plain text, and a second run changes nothing. Ruby core constants are not linked. On a page that is already published, `review-page findings link --key <key> --page [--dry-run]` links the live docs in place (finding text, `body` and `claude_body`, Claude's thread answers, round evidence and reply drafts), skipping what a reviewer wrote, GitHub comments, and posted or finalized findings; then run a private sync so pending comments get the new bodies. `answer` and `round record` link their text themselves.
- `review-page findings combine --findings findings.json --decisions decisions.json --out findings.json` folds each group Claude judged to be the same issue (same root cause and same fix) into its first finding. `decisions.json` is `[{"ids": ["f2", "f5"], "subject": "...", "discussion": "...", "impact": "..."}]`. The kept finding takes the most severe label, the best confidence, `blocking` if any member was, the union of `found_by`, the decision's subject, discussion and impact, `behavior_claim` true if any member's is (a decision may set `behavior_claim` itself to override), `reproduction_steps` from the decision or else the first member that has some, and a `merged_from` entry (`found_by`, `subject`, `discussion`, `impact`, plus `behavior_claim` and `reproduction_steps` where the member has them) for each absorbed finding, which is removed from `findings`, not dropped. Ids are renumbered. It refuses an unknown id, an id in two decisions, fewer than two ids, an empty subject, or an empty impact. The page shows "found by A + B" and "also reported by ..." lines on such a finding.
- `review-page findings check <key> [--json]` prints the review app first (`review app: <url>` or `review app: none (<reason>)`), then lists the findings that break the reproduction rule (see "Reproduction rule"): one line `<id>  <file>:<line>  <subject>  — <reason>` each, then the findings whose steps are flagged (see "Reproduction steps") in the same shape, then `N incomplete` and `M steps flagged`. Exit 0 none, 1 some incomplete or a steps flag you can fix, 3 the page cannot be read (never a pass). A flag that only the reviewer can settle (no review app, a page built before review apps were looked up) is printed but does not change the exit. `--json` prints `{"review_app": {...}, "incomplete": [{"id", "file", "line", "subject", "reason"}], "steps": [{"id", "file", "line", "subject", "reason", "fixable"}]}`.
- `review-page review-app <owner/repo/n>` prints the PR's review app URL (exit 0), `none: <reason>` (exit 1), or exit 3 when GitHub could not be asked. `build` looks it up too and stores it with the page.
- `review-page findings edit <key> <id> [--impact-file <f>] [--steps-file <f>] [--behavior-claim yes|no]` changes only those fields on the finding's doc on the page. It refuses (exit 1) with no option, an unknown id, a GitHub comment, a finalized finding, one already posted to GitHub, or an empty file.
- The plugin's SessionStart hook (`review-page hook session-start`) exports `REVIEW_PAGE_SESSION_ID` to the session (so `round record` can note which session ran a round) and, unless `REVIEW_PAGE_UNATTENDED=1`, tells a session opened in a review's checkout about its page and newest round.

## Sync (when the reviewer says "sync", and before anything is posted)

1. `review-page sync --key <owner>/<repo>/<number> --apply private`. It reads the page, applies the private actions, re-reads GitHub, writes the result back pinned by version (it retries by itself if the reviewer edits meanwhile), and prints what it applied, any problems, and any public actions with their full text and a hash.
2. Show every public action to the reviewer verbatim: kind, `file:line`, body, and for a submit the event and summary. Only after an explicit "go" in chat, run `sync --key ... --apply public --confirm <hash>`. A changed plan refuses with a new hash: show it again. A submit also lists the parked findings it leaves out; show that line too.
   `--apply public` refuses while a finding it would post alone or submit breaks the reproduction rule (see "Reproduction rule"); `--apply private` does not, and the preview lists those findings as problems. Fix them on the page or with `findings edit`, then sync again.
3. A refusal saying the page changed after GitHub was updated: run `sync --key ...` without `--apply` to record what happened. Never re-run the apply.
4. A comment that GitHub shows but the page does not know is imported on the next sync; a pending comment deleted on GitHub sets its finding to `dropped` (or back to `open` with a problem line when the whole review is gone).

## Questions

The reviewer asks about a line, a range or a finding on the page. Questions are held until the reviewer presses "Copy prompt for N questions", which marks them `sent` and copies a prompt to paste into a Claude session. A thread is `{anchor: {kind: line|finding, commit, path, start, end, line_text?, finding_id?}, status: held|sent|answered|resolved, messages: [{who: reviewer|claude, text, at}]}`.

1. `review-page threads --key <owner>/<repo>/<number>` prints the threads. Answer every `sent` one and ignore `held` ones.2. Answer from the code at `anchor.commit` (`git show <sha>:<path>`, `git grep <sha>`), citing `file:line`. A question that needs a sweep of the codebase gets the sweep.
3. A message that asks for a repro ("can you reproduce this", "write a spec that shows it") is a repro request. Ask the server first: `review-page settings get repro_on_request` and `settings get repro_attempts`. Exit 3 means it could not be asked: say so in the answer and attempt nothing. If `repro_on_request` is yes, attempt it up to `repro_attempts` times as described in "Reproduce findings"; if reproductions are not set up for the repository (`repro.runner` is `none`), or it is no, say in the thread that thread repros are off and still answer the rest of the question. A repro needs a finding: a thread anchored on a line has none, so offer one first.
   A message on a finding that asks for manual steps ("Ask for reproduction steps" on the page) is a steps request. Work the steps out from the code at `anchor.commit` and write them for the PR's review app as "Reproduction steps" says. Write them into the finding with `review-page findings edit <key> <finding-id> --steps-file <file>`, which also clears Incomplete, and say so in the answer. When `findings edit` refuses (the finding is finalized, posted, or a GitHub comment), give the steps in the answer only and name the refusal.
4. Write the answer to a temporary file and run `review-page answer --key ... --thread <id> --text-file <file>`. "Changed" means the reviewer added to the thread meanwhile: re-read it and answer the whole thread.
5. A question that turns up a real issue: offer it as a new finding in chat, and on a yes add it to `findings.json`, rebuild, and ask before replacing the page.
6. Never set `resolved`; the reviewer resolves. Summarise the answers in chat, one line each.

## Run a round

A round is the follow-up pass after the PR author pushes or replies to the review: one verdict per reviewer thread, optional new findings, written onto the page for the reviewer. Run one when `review-page round status <key>` exits 0 (1 means not due, 3 could not check, never a pass) or when the reviewer asks for one; when status says due and the reviewer did not ask, offer it instead of starting. `/framework-review-page:round <owner/repo/n>` starts it unattended.

1. `review-page round status <key> --json`. Keep `since`, `head`, `next_round` (this round's number `N`), `specs` (`ran` or `static`), `static_reason` and `reviewer_model`. The range to read is `since` to `head`: the author's replies on the reviewer's threads and the new commits, by id (`git log`, `git diff`, `review-page threads --key <key>`). Nothing is posted in a round: every reply is a draft on the page.
2. One verdict per thread of the reviewer's, from this fixed list: `addressed`, `partly`, `pushed back: sound`, `pushed back: unsound`, `asks you a question`, `untouched`, `outdated, can't tell`. Each cites its evidence (a diff line or the author's reply) and carries a draft reply in the reviewer's voice.
3. New code outside the threads' hunks is re-reviewed by a subagent, on `reviewer_model` when it is set (otherwise the session's model). Verify what it reports against the code, and record what holds as new findings with ids `r<N>-f<k>`, each with `line_text`. Never rewrite a finalized finding (`finalized: true`): say what the round found about it in a verdict or a thread.
4. Specs, by the `specs` value:
   - `ran`: run the specs the new commits touch with `review-page round specs <key> --spec-path <path>... --since <since> --head <head>`. It prints `<path>: <old status> → <new status> (red→green | still red | ...)`; put `red→green` or `still red` on the verdicts it bears on. Then re-run every repro of the PR: `review-page repro list <key>`, and for each `review-page repro run <key> <id> --on <its recorded on> --expect <label=value>...` with the expectations its record has. The head run says whether the fix landed; cite it in the verdict. `round specs` refuses when `repro.runner` is `none`.
   - `static`: every code verdict gets `specs: "not run"` and no repro runs. `round record` rewrites any other claim to `not run` and the page leads with "Static round: no specs were run".
5. Write `assess.json` (`{"verdicts": [{"thread", "verdict", "evidence", "draft_reply", "specs"}], "summary": "..."}`) and, if there are new findings, `findings.json` (`{"findings": [...]}`, same fields as Publish), then run `findings link --findings findings.json --out findings.json --key <key>` on it. Rebuild into the state directory on top of its last build, `build --findings ... --previous <state dir>/build/review-data.json` (`review-page status <key>` prints the state dir; build reads the old file before it writes the new one), then `publish --key <key> --replace --no-sync`. Without `--previous`, a force-push since the last build makes build refuse any finding on a commit it removed, and the page loses those commits' diffs. Rebuilding after `round status` is deliberate: status and specs take their range from the previous round (`rounds.json`) and, for the first round, from the build, so use the `since` and `head` you kept.
6. `review-page round record <key> --round N --specs ran|static [--static-reason "<why>"] --head <head> --assess assess.json [--findings findings.json] [--session <id>]`. It writes `assess/r<N>-*` and `findings/r<N>-f*`, then `round/<N>` last (a rerun skips what exists), then `rounds.json` in the state directory. It refuses a term from the terms file. The session id (`--session`, else `REVIEW_PAGE_SESSION_ID` in the environment) is recorded in `rounds.json`; the page never offers to start or resume a session.
7. `review-page findings check <key>`: the round's new findings fall under the reproduction rule (see "Reproduce findings"). Write steps on the review app (see "Reproduction steps") for each one it lists or flags with `findings edit <key> <id> --steps-file <file>`, or `--behavior-claim no`, and rerun until it exits 0; exit 3 means it could not check, so say so.

## Guided setup

Run this when `review-page setup status` says setup is due, or whenever the user asks to set up, change or check the review page. Everything has a working default, so a user who wants none of it can say so and nothing is written.

1. Run `review-page config show` and, if the server answers, `review-page settings get`. Tell the user the current values and where each comes from. A value that comes from an environment variable cannot be changed here: say so.
2. Go through the options one at a time. For each, say in a sentence what it does and what happens if it is left alone, give the current value, and ask. Skip an option the user does not care about; never ask about all of them in one message.
   - **Auto-update** (`auto_update`): Claude Code leaves auto-update off for third-party marketplaces, so a new plugin version reaches the user only when they run `/plugin update`. Say that, and recommend yes. `review-page config set auto_update yes` writes the key and turns auto-update on right away for the marketplace this plugin was installed from (it prints what it changed, or that the copy was not installed from a GitHub marketplace); the hook re-applies it at each session start. New versions then load at the next session start. Left unset, nothing is touched, and the user's own toggle in `/plugin` stays theirs.
   - **Shared server** (`site_url`): ask whether the user uses a server someone else runs. If so, set `site_url` to its address and skip the server options below, which are about the server this machine runs.
   - **Server** (`server.bind`, `server.allow_hosts`, `server.db`): the default listens on `127.0.0.1` with a port it keeps, accepts only that address and `localhost`, and keeps its database in the state dir. Ask whether it should listen on another address (so another machine can reach it) or use an existing database file; set only what they name.
   - **Local server binary** (`server_bin`): the default downloads the pinned release. Ask only if the user builds the server themselves.
   - **Service** (`review-page serve install`): offer it (see Links that keep working) so links survive restarts and reboots; run it only on a yes, and again after `server.bind` changes.
   - **Reach it from another machine**: the optional step under "The server", ending with the `healthz` check; it sets `page_url` and adds to `server.allow_hosts`.
   - **Backups** (`server.backup.on`, `server.backup.dir`, `server.backup.keep`): a daily copy, 14 kept next to the database. Ask only whether those defaults suit.
   - **Watch and dispatch** (settings `watch_on`, `dispatch_on`, `dispatch_rounds`, `dispatch_reviews_per_day`, `dispatch_rounds_per_day`; keys `watch.repos`, `watch.interval`, `dispatch.review_command`, `dispatch.round_command`, `dispatch.round_settle`): watching keeps pages up to date and is on. Ask which repositories to watch for review requests, and whether the server should start review and round sessions by itself (it spends tokens; off by default). When they turn dispatching on, ask both: the quiet period before a round (`dispatch.round_settle`, default 30 minutes) and the daily caps on dispatches (`dispatch_reviews_per_day`, default 5, and `dispatch_rounds_per_day`, default 4; 0 = no cap). Then explain the dispatch commands before asking about them. The server starts each unattended session by running a command: `dispatch.review_command` for a new review request and `dispatch.round_command` for a new round. By default these are `claude -p "/framework-review-page:review {key}"` and `claude -p "/framework-review-page:round {key}"`, a headless Claude Code session that runs this plugin's review or round command for that pull request and exits. In practice that means: it runs on the user's own Claude login and usage, one session at a time, with nobody watching; it finds the clone through the repository's `local_dir`; it gets only the service's `PATH` and `XDG_*` environment; and its output goes to a log listed under "Recent dispatches" on the settings page. Ask whether that default suits them, or whether they already have their own way to start Claude sessions (a script that queues them, prepares a working copy, picks a model or runs them under a supervisor). If they do, take that command as a JSON argument list; it can use `{key}`, `{owner}`, `{repo}`, `{number}` and `{url}`, and it must not return until the session has ended, because the server runs one dispatch at a time.
   - **Terms file** (`terms_file`): a file listing words that must never appear in a comment, such as internal project names. The default checks nothing.
   - **Extensions** (`extensions`): ask only if the user mentions one.
   - **Repro settings** (`repro_on_request`, `repro_attempts`, `repro_eager`): whether Claude may try to reproduce a finding with a spec when asked in a thread, how many attempts it gets, and whether every new page expects a repro for each finding. These live on the server and apply to every review on it.
   - **Per repository**: ask which repositories the user reviews, then for each, one at a time: `local_dir` (their clone, needed when the server dispatches), `review.skills`, `review.checkout` (and its commands when `command`), reproductions ("Set up reproductions" below), publishing them (`repro.publish.*`, see "Publishing reproductions"), and rounds (`round.specs`, `round.reviewer_model`). Write these with `config set --repo owner/name`.
3. Write only the answers the user gave: `review-page config set <key> <value>` (several paths for `extensions`), `review-page config unset <key>` to go back to the default, `review-page settings set <key> yes|no|<n>`. A key the user did not change is never touched, and a value they already have is not rewritten.
4. The server reads its keys (`server.*`, `watch.*`, `dispatch.*`) only when it starts; `page_url` and the rest are read by each command and need no restart. If any of them changed and a server is running, run `review-page serve restart` once now, not after each key (or `serve install` again if `server.bind` changed).
5. Finish by running `review-page config show` again and reading back what changed.
6. Run `review-page setup done`, so `setup status` stops asking until a later version adds something.

## Set up reproductions

Run this when the user asks to set up reproductions for a repository, or when `review-page repro run` refuses with "reproductions are not set up". It decides how a spec is run at an old commit of that repository. Everything here is read-only until the check passes: run nothing from the repository while investigating.

1. Find the repository's name (`owner/name`) and the checkout. Run `review-page config show --repo owner/name` and report what is already set.
2. Read, without running anything: the CI workflows, `bin/`, compose files, the Makefile or task runner, the README and contributing docs, the test framework's config, and whether the checkout is git or jj. Note what a test run needs: a database, an `.env` file, services, a build step, installed dependencies.
3. Propose the settings, each with the file and line that justifies it. Quote the evidence; do not guess a value you cannot trace to a file.
   - `repro.runner`: `auto` when one test command, run in a fresh checkout after some setup, is enough. `command` when the repository's own tooling must run each revision (a container, a remote runner): then `repro.command` gets one command that receives `{rev}`, `{spec_file}`, `{spec_path}`, `{patch}`, `{json_out}` and `{repo_dir}` and exits 0 for a passing spec, 1 for a failing one and 3 for "could not run".
   - `repro.setup`: the commands a fresh checkout needs before the test runs (install dependencies, copy an env file). Each is an argument list, run with the checkout as the working directory. Never a shell string.
   - `repro.test_command`: the command that runs one spec, with `{spec_path}` (repository-relative) and, for the rspec classifier, `{json_out}` (where it writes its JSON report).
   - `repro.classifier`: `rspec` when the test command can write an RSpec JSON report (a failed example whose exception is an expectation failure counts as the spec failing; anything else is an error), otherwise `exit_code` (0 passes, 1 fails, anything else is an error).
   - `repro.display_command`: how the test command is written for a reader, with `{spec_path}`.
   - `repro.timeout` only if the default 1800 seconds is wrong.
4. Ask the user where the repository's spec-writing guidance lives (a docs file, a skill, a style guide) and set `repro.guidance` to it; "nowhere" is a valid answer.
5. Write the two probe specs in the repository's own test style, as files outside the checkout: one that passes at the checkout's HEAD commit and one that fails there on an assertion, not on a load or syntax error. Put the candidate settings in a JSON file outside the checkout (`{"repro": {"runner": "auto", ...}}`) and run `review-page repro check --repo owner/name --spec-path <repo-relative path> --pass-file <file> --fail-file <file> --config <candidate.json>`; add `--patch <file>` if the repository will use removal patches. The check runs both specs at HEAD through the proposed runner and classifier and also requires the checkout to be byte-identical afterwards. Explain any refusal from its output, adjust the proposal with the user and run it again.
6. Only after `repro check: ok`, save the settings with `review-page config set --repo owner/name <key> <value...>` one key at a time, then read them back with `config show --repo owner/name`. If the check never passes, save nothing and say what blocked it.

## Reproduction steps

Every `reproduction_steps` text, wherever it is written (a review, a round, a steps request, after a spec repro), is for a reviewer to follow on the PR's review app, not on a developer machine.

- Get the review app from `review-page review-app <key>` (or the first line of `findings check`). It comes from the PR's GitHub deployment of its head commit. Never build a URL from a naming pattern or copy one from another PR.
- Link every page you visit in full on the review app (`https://<review app>/configure/...`), never "open the configurator". Hardcode the exact product, option labels and button text, read from the code or the page.
- Do setup through the review app's admin, with full admin links. Use a console snippet only for one-time setup the admin cannot reach, and say why.
- When a spec reproduced it with setup the review app cannot do (synthetic media, factories, time travel), describe the closest real setup on the review app and say in one line what differs from the spec.
- The review app may ask for a password. Never write credentials into the steps or into a URL.
- End with what you see and what you should see.
- When there is no review app (`none: <reason>`), say so at the top of the steps with the reason, and still write the steps so they can be followed once one exists. The finding stays flagged for the reviewer; that flag does not fail `findings check`.

## Reproduce findings

A finding that claims behaviour ("raises", "can't lower the quantity", a regression) can be tried with one spec, so the page says reproduced or not instead of "argued from reading". `review-page repro` keeps the spec and its runs with the review (`<state>/repro/<id>/`), runs it at old commits through the repository's runner and writes a verdict record.

First ask the server: `review-page settings get repro_eager` and `settings get repro_attempts` (exit 3 is "could not ask": stop and say so, never assume a value). With `repro_eager` no, attempt nothing and say so in the report; a repro asked for in a finding's thread is separate (`repro_on_request`). With it yes, each finding a spec could show gets one spec. If `repro.runner` is `none` for the repository, offer "Set up reproductions" instead of attempting anything.

**Reproduction rule.** A finding Claude wrote that claims behaviour (`behavior_claim` true) must show how to see it: `reproduction_steps`, or a spec repro that ran (a `reproduced` or `not_reproduced` record on the page). A skipped repro (`repro skip`) or one that could not run does not count; a dropped finding, a GitHub comment and a page built before the claim was recorded are exempt. The rule is checked after the repros, never at build, because a spec repro is written after the page exists: run `review-page findings check <key>`, write steps for each finding it lists with `findings edit <key> <id> --steps-file <file>` (or `--behavior-claim no` when the finding does not in fact claim behaviour), and rerun until it exits 0. Exit 3 means it could not check: say so. Sync enforces the rule on public apply: a post-alone or submit that would publish a finding breaking it is refused. A spec is never the only evidence a reviewer can follow: a `reproduced` finding with no steps is flagged by `findings check`, the sync report and the page until it has steps on the review app, and so are steps that do not link the review app.

1. Read the repository's spec-writing guidance (`repro.guidance` in `config show --repo owner/name`) before writing the spec. Write ONE spec at the highest practical level (request, then system, then unit). Assert the behaviour the finding claims would be correct, so the spec FAILS when the finding is right; a "raises" claim is `expect { ... }.not_to raise_error`. Never edit application code. A spec that calls out over HTTP needs an existing recorded response; nothing may record live. Write the claim as one short paragraph saying what goes wrong and when.
2. `review-page repro new <key> <finding-id> --spec-path <repo-relative path> --spec-file <file> --claim-file <file>`. The finding id is the finding's id on the page (`[a-z0-9-]+`, never ending in `-without`, `-breaks` or `-copy`). `repro edit` replaces only what it is given; `repro list <key>` shows the spec and verdict per finding.
3. `review-page repro run <key> <finding-id> --on <mode>`, the mode picked by what the finding claims:
   - a commit introduced it: `--on <finding commit>` (runs it, its parent, the head; the parent is the control). Use `--on first` when the claim is about the PR as a whole but starts in its first commit.
   - the PR as it stands is wrong, whatever commit did it: `--on head` (the head, then the base; the base passing is the control).
   - the bug is already on the base and the PR only touches it: `--on base` (the base, then the head).
   Override a default only when the claim says so, for example `--expect parent=pass` when the parent must pass for the finding to hold. The head defaults to the built review's head and the base to its merge base; `--head` and `--base` override them. Exit 0 is reproduced or not reproduced, exit 3 is "could not check" (say why from the record), exit 1 is refused, exit 2 is usage.
4. At most `repro_attempts` attempts per finding: when the first is `not_reproduced` or exit 3, `repro edit` the spec and `repro run` again. For every finding you skip, `review-page repro skip <key> <finding-id> --reason "<why>"` (for example "needs production data", "naming claim, not behaviour").
5. After the page exists: `review-page repro upload <key>`. It checks every record, writes each to the page and prints the page link. With `repro.publish.auto` on for the repository, it first publishes every reproduced repro that has no branch yet for its subject (see "Publishing reproductions"). A repro whose subject the author force-pushed away is first re-run on the head commit with the same title and author (exactly one, from the build's rewritten commits, else it is listed as not published with the reason), and the new verdict is what gets uploaded; a publish that fails is listed and the command exits 1 after uploading the rest.
6. For every `reproduced` finding, write manual steps on the review app (see "Reproduction steps") with `findings edit <key> <id> --steps-file <file>`; `repro run` prints that command. The spec shows the code is wrong; the steps let the reviewer see it in the product.

**A blocked command ends that attempt.** If a hook, guard or permission check blocks a command while you reproduce a finding, do not run the same thing another way (another command, `docker exec`, a copy of the spec somewhere else, a wrapper script). Record `review-page repro skip <key> <finding-id> --reason "blocked: <what blocked it and its message>"`, move on to the next finding, and name the block in your report. The block may be wrong, but deciding that is the user's job.

**A claim that code is unneeded** ("this callback can go", "works without X") is not shown by a spec on the PR as it stands: the spec must run with X removed.

- Make a patch that removes X (and only X: no new files, nothing that touches the spec) and pass it as `repro new`/`repro edit --without-patch <file> --removal-title "<title>"`. Optionally a second patch with `--breaks-patch <file> --breaks-title "<title>"` that also removes the mechanism that would still do the job, so the spec has to fail without both.
- `repro run <key> <id> --on <mode> --without` runs the spec on temporary checkouts: `subject` (X removed, expected pass), `unchanged` (X kept, expected pass), `sensitive` (X and the mechanism removed, expected fail; only with a breaks patch) and `head`. A pass with no `sensitive` run is weak: the spec might pass for any reason, so make the breaks patch unless nothing else could do the job. `--on base` makes no run with `--without`.

A `not_reproduced` finding is not dropped: it shows red on the page and the reviewer decides. A repository without reproductions set up attempts none; the page says "Not attempted" with the recorded reason.

## Publishing reproductions

A comment can link the spec and each run instead of quoting the spec. For a finding with a run repro, `sync` previews one commit on a new branch of the PR's repository: the subject commit's tree plus the spec and one `repro-runs/<run>.md` file per run (a removal repro adds a commit with the removal beneath it). Give the finding a title first: `review-page repro edit <key> <id> --title "<title>"` (72 characters at most). The commit message is that title, the claim, a line per run, how to run the spec, and the configured trailers.

By default nothing is pushed until `sync --apply public --confirm <hash>`, and the reviewer says to go only after seeing the exact commit message, files and the comment text `sync` printed. With `repro.publish.auto` on (off by default), `repro upload` publishes each reproduced repro (a removal repro only once its sensitivity is shown) as soon as it is uploaded, whatever the finding's decision, without a preview or a go, in attended and unattended sessions alike; a repro with no title takes its finding's subject, unless that is over 72 characters, in which case it is left unpublished and named in the failure list until `repro edit --title` gives it one. This covers repro branches only: comments and the review submit stay public actions that need the go. The branch is `<prefix><n>/<id>-<k>`; it is never moved or reused. Publishing refuses when a local term, an issue or PR reference (`#<n>`) is in the text, when the subject or a commit under it is not on origin, or when `repro.publish.check_command` exits non-zero.

Per repository (`config set --repo owner/name <key> <value...>`): `repro.publish.auto` (default no; publish on `repro upload`), `repro.publish.branch_prefix` (default `<your GitHub login>/repro/`), `repro.publish.trailers` (lines added last), `repro.publish.skip_ci` (default yes), `repro.publish.run_hints` (`git`, `jj` or both; default `git`) and `repro.publish.check_command` (an argument list run with the message file and each published file appended). The test command shown to readers is `repro.display_command`.

`review-page repro published <key>` lists what was published. When the PR is merged or closed, offer `review-page repro clean <key> --dry-run`, and with the reviewer's go-ahead `repro clean <key>`, which deletes those branches from origin.

## Settings

`review-page settings get [<key>]` and `settings set <key> yes|no|<n>` read and change the server's settings: `repro_on_request` (answer repro requests in threads), `repro_attempts` (attempts per finding) and `repro_eager` (stamp new pages as expecting a repro for every finding). They apply to every review on that server. A server that cannot be asked is exit 3, never a default.

## The server: reach, backup, watch and dispatch

The server is configured with `review-page config set <key> <value>` (`config show` lists the current values):

- `server.bind`: `ip:port` it listens on (default `127.0.0.1` and a port it keeps). The installed socket, the printed URL and the health checks all use it; run `serve install` again after changing it. Never bind `0.0.0.0`: the server refuses.
- `server.allow_hosts`: the Host headers it accepts (default the bind and localhost with its port).
- `server.db`: the database file. `server.backup.on` (default yes), `server.backup.dir` (default `backups/` next to the database) and `server.backup.keep` (default 14): a daily SQLite backup.
- `watch.interval` (seconds, default 300) and `watch.repos` (owner/name repositories searched for review requests).
- `dispatch.review_command` (default `claude -p "/framework-review-page:review {key}"`) and `dispatch.round_command`: what a dispatch starts.
- `dispatch.round_settle` (seconds, default 1800, 0 = no wait): how long a pull request must stay unchanged before a round is considered, so several pushes in a row make one round.

The settings `watch_on` (default on), `dispatch_on` and `dispatch_rounds` (`review-page settings set <key> yes|no`) switch the behaviour. Watching checks the pull request of every page and runs `sync --key <key>` when one changed. Dispatching starts the review command for a pull request that asks for the reviewer's review in a `watch.repos` repository and has no page, and with `dispatch_rounds` the round command when `round status <key>` exits 0. Dispatching spends tokens, so it is off until the reviewer turns it on: ask, never switch it on yourself. Two caps limit what the server starts per UTC day, `dispatch_reviews_per_day` (default 5) and `dispatch_rounds_per_day` (default 4); 0 means no cap, and a dispatch over the cap waits for the next UTC day rather than being dropped. One dispatch runs at a time, unattended (`REVIEW_PAGE_UNATTENDED=1`). A dispatched session gets the service's environment (`PATH` and `XDG_*` only), so `claude` and `gh` must be on that `PATH` and logged in.

### Reach it from another machine

Optional: offer it, never force it. Ask which of these the reviewer wants.

1. Local only (the default). Nothing to do.
2. Tailscale. On the reviewer's yes run `tailscale serve --bg --https=443 http://<bind>`, set `page_url` to the https `ts.net` name it prints, and add that host to `server.allow_hosts`.
3. Their own reverse proxy. Ask the hostname, set `server.allow_hosts` and `page_url`, and print a Caddy snippet for them to add: `<host> { reverse_proxy <bind> }`. Never write or reload proxy config.

Each ends with `curl -s -o /dev/null -w '%{http_code}' <page_url>/healthz`, which must print 200.

## Configuration and extensions

The config file is `~/.config/framework-review-page/config.json` (`$XDG_CONFIG_HOME` if set); change it with `review-page config`, not by hand. Its keys, with the environment variable that overrides each:

- `site_url` (`REVIEW_SITE_URL`): an existing server to use instead of starting one.
- `page_url` (`REVIEW_SITE_PAGE_URL`): the address printed in links, when it differs from `site_url`.
- `server_bin` (`REVIEW_SITE_BIN`): a local server binary. Otherwise the pinned release is downloaded on first use.
- `terms_file` (`GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS`): a file of terms that must not appear in a comment, one per line. Build and sync refuse a comment that contains one unless the PR itself uses it.
- `auto_update` (no environment variable): `yes` keeps Claude Code's auto-update on for the marketplace this plugin was installed from (`config set` applies it at once, the session-start hook re-applies it); `no` or unset leaves it alone.
- `extensions` (`REVIEW_PAGE_EXTENSIONS`): Ruby files loaded at startup that can add verbs and a repro publisher. running `review-page` with no arguments lists the verbs they add, and `lib/registry.rb` documents the contract.

`review-page serve start|stop|status` controls the local server directly.

### Per-repo settings

Settings that differ per repository (`review-page config show --repo owner/name` lists them with what each does) come from three layers, lowest to highest: the built-in defaults, a team file `.review-page.json` in the repository root (the nearest ancestor of the working directory holding `.git` or `.jj`), and the config file's `repos` entry for `owner/name`. Objects merge key by key; lists and scalars are replaced. The team file is skipped when the checkout's `origin` names a different GitHub repository. Keys nobody knows are reported as ignored.

- `review-page config show --repo owner/name` prints each key with its value and the layer it came from, then ignored keys and the team file that was read (or why not).
- `review-page config set --repo owner/name <key> <value...>` writes into the config file's `repos.owner/name`; it checks the key and the value. `config unset --repo owner/name <key>` removes it.
- Keys: `repro.runner` (`auto`, `command` or `none`, default `none`), `repro.classifier` (`rspec` or `exit_code`), `repro.guidance` (where the repo's spec-writing guidance lives), `repro.setup` (commands run in the temporary checkout before the test), `repro.test_command` (auto runner), `repro.command` (command runner), `repro.timeout` (seconds, default 1800) and `repro.display_command` (the test command shown to readers), `round.specs` (`auto` or `static`, default `auto`) and `round.reviewer_model` (model that re-reviews new code in a round; default the session's). `review.skills` (skills a review runs, default `code-review`), `review.checkout` (`auto` or `command`, default `auto`), `review.checkout_command` (command checkout: prints the directory as its last stdout line; `{key}` `{owner}` `{repo}` `{number}` `{head_ref}` `{head_sha}`) and `review.finish_command` (the same placeholders plus `{dir}`). `local_dir` (your clone of the repository, used by `checkout up` and repro runs when the command does not run inside one, such as a review the server dispatches). `config show --repo owner/name` says what each does.
- A list value (`repro.command`, `repro.test_command`) is one JSON array argument, e.g. `config set --repo acme/shop repro.command '["bin/run","--rev","{rev}"]'`, or several plain arguments; `repro.setup` is a JSON array of arrays. Values may start with `--`.

### Links that keep working

The local server keeps the same port across restarts. It keeps running while it watches the pages' pull requests (the default), but with `watch_on` off it exits after 15 idle minutes, and a reboot stops it either way, so an old link dies unless something starts it again.

- Before you hand out a link to an existing page (the user asks for it again, or you mention it after a pause), run `review-page serve ensure`. It prints the server's address and starts the server if needed. `publish` and `sync` already do this.
- When the page shows "The review server has stopped", run `review-page serve ensure` and tell the user to reload.
- `review-page serve install` makes the user's own service manager (systemd user units on Linux, a launchd agent on macOS) hold the port, start the server at login (so watching and dispatch resume after a reboot) and again on the first request after an idle exit, so links survive idle exits and reboots. With `watch_on` off the server still exits when idle. The socket may bind an address that is not up yet, such as a VPN address at boot. The service keeps the `PATH` (and `XDG_*`, `REVIEW_SITE_BIN`) it was installed with, so dispatched commands find the same tools whichever session updates it later; run `serve install` again to record a new `PATH`. `serve uninstall` removes it. It only touches the user's own account and listens on `server.bind` (default `127.0.0.1`). Offer it in guided setup when `site_url` is not set, say plainly what it installs, and run it only on a yes. If no user service manager answers, it says so and the server keeps starting on demand.
- Links work on the machine that runs the server. Sharing a page with someone else needs a shared server (`site_url`).

## Does not

Approve or request changes unless the reviewer chose that verdict on the page and said to go; edit or delete anyone's posted comment; post from a page action without the chat confirmation; put anything about the reviewer's machine or setup into a comment.

## Known gaps

- `post_single` uses the REST comment endpoint and is untested while the reviewer also has a pending review; GitHub may refuse with 422. If it does, the error is printed: offer to add the comment to the review instead.
- Only the first 100 review threads are read. A reply edited on GitHub is overwritten by the page's text on the next `update_reply`.
- Nothing pushes a sent batch of questions into a session: the button only copies the prompt.
