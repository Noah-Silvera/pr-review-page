---
name: review-page
description: Publish the findings of a pull request review as a private page where the reviewer edits them, asks about any line and builds the GitHub review, then sync the page with GitHub. Use when asked to publish the review, open the review page, sync the review, post the review, or answer the questions asked on the review page.
license: MIT
---

# Review page

The page is the reviewer's, GitHub is the truth, and Claude only moves between them. The CLI is `review-page` (the plugin's `bin/`, Ruby 3.4+, `gh` signed in). It talks to a small local server that holds the page; with no `site_url` configured it starts one on `127.0.0.1` by itself and stops it after 15 idle minutes. Exit codes: 0 ok, 1 refused (the message says what to fix), 2 usage, 3 could not check (GitHub or the server is unreachable). Quote an exit 3, never treat it as a pass.

A page's key is `<owner>/<repo>/<number>`. Each review has a state directory, `$XDG_STATE_HOME/framework-review-page/reviews/<owner>/<repo>/<number>/` (`~/.local/state` by default), that `build` and `publish` use unless told otherwise; it holds `build/` and the `url` that `publish` writes. `findings.json` can live anywhere outside the repository.

## The model

- Each finding has a **decision** that the page sets: `open`, `approved` (goes into the reviewer's pending review), `post_now` (a single public comment) or `dropped`. `gh/<id>` holds what GitHub has for it (`none`, `pending`, `posted`). `sync` makes GitHub match the decisions and never touches a comment that is already posted.
- A **parked** finding (`parked: true`) is treated as `open` by sync: it is never added or posted and its pending comment is removed, but its decision and text stay for a later review. A **finalized** finding (`finalized: true`) is locked: the page stops editing its text and Claude never rewrites it.
- **Private** actions (adding to, editing in, or removing from the reviewer's pending review) only touch a review that nobody else can see, so `sync --apply private` runs them without asking.
- **Public** actions (`post_single`, `submit_review`, and a repro publish when an extension provides one) run only with `--apply public --confirm <hash>`, and only after the reviewer says to go in chat for the exact text `sync` printed. A click on the page is never that sign-off.
- Comments already on the PR, the reviewer's own or anyone else's, are imported. The reviewer may also submit the pending review on GitHub; the next sync marks it posted.
- The page cannot read GitHub. "Live" means the last sync.

## Publish (once per PR)

1. Get the findings from whatever review you ran (a code review of the whole diff, a commit-by-commit pass, or both). One entry per issue; mark it `verified` only if you checked it against the code.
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
       "suggestion": "Optional prose.",
       "suggestion_code": "Optional: the full replacement line(s), rendered as a GitHub suggestion block."
     }],
     "dropped": [{ "subject": "Something considered and rejected", "reason": "why" }]
   }
   ```

   Labels: `issue suggestion nitpick question thought praise chore commit`. Tags: `blocking non-blocking if-minor`. Confidence: `verified plausible reproduced not_reproduced` (the last two come from a repro, see Extensions). `id` matches `[a-z0-9-]+` and is unique. `commit` is the PR commit that last touched `file:line` (`git blame`), and `line` is a line of the PR's head.
   From a code review that reports findings as JSON (`file`, `line`, `short_summary`, `summary`, `failure_scenario`, `category`, `verdict`), write that report to a file and run `review-page findings from-code-review --input report.json --repo owner/name --pr 123 --out findings.json [--tag blocking|non-blocking|if-minor]`. `CONFIRMED` becomes `verified`, anything else `plausible`; a correctness or security category is an `issue`, other categories a `suggestion`. Each finding's `commit` is found by `git blame` in the current checkout (run it at the PR head), falling back to the last PR commit that touched the file. Set `tag` per finding yourself afterwards; the flag only sets the default. A review skill of your own only has to produce the `findings.json` above.
3. `review-page build --findings findings.json` (writes to the state directory's `build/`; `--out <dir>` picks another place). Exit 1 lists the schema problems, or a finding that names something the repository itself never mentions but that appears in the configured terms file: reword it. Re-run until it is clean.
4. `review-page publish --key <owner>/<repo>/<number>` (or `--dir <dir>` holding a `build/`) uploads the page, seeds the findings, runs one sync so the reviewer's pending review and the PR's comments come in, writes `url` and prints the link. It refuses when the PR already has a page. If the first sync fails (for example `gh` is not signed in), the page is still created and the error names the `sync --key ... --apply private` to run once it is fixed; a second `publish` would refuse. Give the reviewer the link.

`review-page status <ref> [--json]` prints what is known about one review: its state directory, link, the head the page was built at, the checkout it came from, any live run (pid, kind, whether it is still alive) and whether the page exists on the server. `<ref>` is `owner/repo/number`, a pull request URL or a bare number (the current repository). It exits 0 whenever it could check; an unreachable server is exit 3. `review-page list [--json]` lists every review in the state directory without asking the server.

Replacing a page after the author pushes: ask first, then rebuild into a fresh directory with `build --findings findings.json --out build2/ --previous build/review-data.json` and run `publish --dir <dir> --replace`. The reviewer's findings and decisions stay; only the page's metadata is rewritten, missing docs are created, and findings on commits a force-push removed are kept under "Rewritten commits". `--no-sync` skips the sync that follows.

## Sync (when the reviewer says "sync", and before anything is posted)

1. `review-page sync --key <owner>/<repo>/<number> --apply private`. It reads the page, applies the private actions, re-reads GitHub, writes the result back pinned by version (it retries by itself if the reviewer edits meanwhile), and prints what it applied, any problems, and any public actions with their full text and a hash.
2. Show every public action to the reviewer verbatim: kind, `file:line`, body, and for a submit the event and summary. Only after an explicit "go" in chat, run `sync --key ... --apply public --confirm <hash>`. A changed plan refuses with a new hash: show it again. A submit also lists the parked findings it leaves out; show that line too.
3. A refusal saying the page changed after GitHub was updated: run `sync --key ...` without `--apply` to record what happened. Never re-run the apply.
4. A comment that GitHub shows but the page does not know is imported on the next sync; a pending comment deleted on GitHub sets its finding to `dropped` (or back to `open` with a problem line when the whole review is gone).

## Questions

The reviewer asks about a line, a range or a finding on the page. Questions are held until the reviewer presses "Copy prompt for N questions", which marks them `sent` and copies a prompt to paste into a Claude session. A thread is `{anchor: {kind: line|finding, commit, path, start, end, line_text?, finding_id?}, status: held|sent|answered|resolved, messages: [{who: reviewer|claude, text, at}]}`.

1. `review-page threads --key <owner>/<repo>/<number>` prints the threads. Answer every `sent` one and ignore `held` ones.
2. Answer from the code at `anchor.commit` (`git show <sha>:<path>`, `git grep <sha>`), citing `file:line`. A question that needs a sweep of the codebase gets the sweep.
3. A message that asks for a repro ("can you reproduce this", "write a spec that shows it") is a repro request. Ask the server first: `review-page settings get repro_on_request` and `settings get repro_attempts`. Exit 3 means it could not be asked: say so in the answer and attempt nothing. If `repro_on_request` is yes, attempt it up to `repro_attempts` times with whatever repro verb an extension provides; if there is none, or it is no, say in the thread that thread repros are off and still answer the rest of the question. A repro needs a finding: a thread anchored on a line has none, so offer one first.
4. Write the answer to a temporary file and run `review-page answer --key ... --thread <id> --text-file <file>`. "Changed" means the reviewer added to the thread meanwhile: re-read it and answer the whole thread.
5. A question that turns up a real issue: offer it as a new finding in chat, and on a yes add it to `findings.json`, rebuild, and ask before replacing the page.
6. Never set `resolved`; the reviewer resolves. Summarise the answers in chat, one line each.

## Guided setup

Run this on first use (when `review-page config show` prints no value for any key and no config file exists), or whenever the user asks to set up, change or check the review page. Everything has a working default, so a user who wants none of it can say so and nothing is written.

1. Run `review-page config show` and, if the server answers, `review-page settings get`. Tell the user the current values and where each comes from. A value that comes from an environment variable cannot be changed here: say so.
2. Go through the options one at a time. For each, say in a sentence what it does and what happens if it is left alone, give the current value, and ask. Skip an option the user does not care about; never ask about all of them in one message.
   - **Server** (`site_url`, `page_url`): the default is a private server started on `127.0.0.1` when needed and stopped after 15 idle minutes; links work on this machine only. If no `site_url` is set, also offer `review-page serve install` (see Links that keep working) so old links survive idle exits and reboots. Ask only whether the user already runs a shared server; if so, set `site_url` to its address, and `page_url` only if links should show a different address.
   - **Local server binary** (`server_bin`): the default downloads the pinned release. Ask only if the user builds the server themselves.
   - **Terms file** (`terms_file`): a file listing words that must never appear in a comment, such as internal project names. The default checks nothing.
   - **Extensions** (`extensions`): ask only if the user mentions one.
   - **Repro settings** (`repro_on_request`, `repro_attempts`, `repro_eager`): whether Claude may try to reproduce a finding with a spec when asked in a thread, how many attempts it gets, and whether every new page expects a repro for each finding. These live on the server and apply to every review on it.
3. Write only the answers the user gave: `review-page config set <key> <value>` (several paths for `extensions`), `review-page config unset <key>` to go back to the default, `review-page settings set <key> yes|no|<n>`. A key the user did not change is never touched, and a value they already have is not rewritten.
4. Finish by running `review-page config show` again and reading back what changed.

## Settings

`review-page settings get [<key>]` and `settings set <key> yes|no|<n>` read and change the server's settings: `repro_on_request` (answer repro requests in threads), `repro_attempts` (attempts per finding) and `repro_eager` (stamp new pages as expecting a repro for every finding). They apply to every review on that server. A server that cannot be asked is exit 3, never a default.

## Configuration and extensions

The config file is `~/.config/framework-review-page/config.json` (`$XDG_CONFIG_HOME` if set); change it with `review-page config`, not by hand. Its keys, with the environment variable that overrides each:

- `site_url` (`REVIEW_SITE_URL`): an existing server to use instead of starting one.
- `page_url` (`REVIEW_SITE_PAGE_URL`): the address printed in links, when it differs from `site_url`.
- `server_bin` (`REVIEW_SITE_BIN`): a local server binary. Otherwise the pinned release is downloaded on first use.
- `terms_file` (`GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS`): a file of terms that must not appear in a comment, one per line. Build and sync refuse a comment that contains one unless the PR itself uses it.
- `extensions` (`REVIEW_PAGE_EXTENSIONS`): Ruby files loaded at startup that can add verbs and a repro publisher. running `review-page` with no arguments lists the verbs they add, and `lib/registry.rb` documents the contract.

`review-page serve start|stop|status` controls the local server directly.

### Per-repo settings

Settings that differ per repository (`review-page config show --repo owner/name` lists them with what each does) come from three layers, lowest to highest: the built-in defaults, a team file `.review-page.json` in the repository root (the nearest ancestor of the working directory holding `.git` or `.jj`), and the config file's `repos` entry for `owner/name`. Objects merge key by key; lists and scalars are replaced. The team file is skipped when the checkout's `origin` names a different GitHub repository. Keys nobody knows are reported as ignored.

- `review-page config show --repo owner/name` prints each key with its value and the layer it came from, then ignored keys and the team file that was read (or why not).
- `review-page config set --repo owner/name <key> <value...>` writes into the config file's `repos.owner/name`; it checks the key and the value. `config unset --repo owner/name <key>` removes it.
- Keys: `repro.runner` (`auto`, `command` or `none`, default `none`), `repro.classifier` (`rspec` or `exit_code`) and `repro.guidance` (where the repo's spec-writing guidance lives).

### Links that keep working

The local server keeps the same port across restarts, but it exits after 15 idle minutes, so an old link dies unless something starts it again.

- Before you hand out a link to an existing page (the user asks for it again, or you mention it after a pause), run `review-page serve ensure`. It prints the server's address and starts the server if needed. `publish` and `sync` already do this.
- When the page shows "The review server has stopped", run `review-page serve ensure` and tell the user to reload.
- `review-page serve install` makes the user's own service manager (systemd user units on Linux, a launchd agent on macOS) hold the port and start the server on the first request, so links survive idle exits and reboots, and nothing runs while the page is unused. `serve uninstall` removes it. It only touches the user's own account and only listens on `127.0.0.1`. Offer it in guided setup when `site_url` is not set, say plainly what it installs, and run it only on a yes. If no user service manager answers, it says so and the server keeps starting on demand.
- Links work on the machine that runs the server. Sharing a page with someone else needs a shared server (`site_url`).

## Does not

Approve or request changes unless the reviewer chose that verdict on the page and said to go; edit or delete anyone's posted comment; post from a page action without the chat confirmation; put anything about the reviewer's machine or setup into a comment.

## Known gaps

- `post_single` uses the REST comment endpoint and is untested while the reviewer also has a pending review; GitHub may refuse with 422. If it does, the error is printed: offer to add the comment to the review instead.
- Only the first 100 review threads are read. A reply edited on GitHub is overwritten by the page's text on the next `update_reply`.
- Nothing pushes a sent batch of questions into a session: the button only copies the prompt.
