# Working in this repository

`pr-review-page` is a Claude Code plugin: it takes a pull request review's findings, publishes
them as an editable page, answers questions on it, and syncs the reviewer's decisions with
GitHub.

## The core only takes findings in

Review behaviour belongs in the review skill that produces the findings, not here. What to look
for, which checks to run, how to word a finding, a team's QA style: all of it goes into the
skill or agent that writes `findings.json` (`docs/findings.md`). The core checks the file,
builds the page, and enforces the few rules a page can check by itself (the reproduction rule,
the written-comment rule). Keeping it that way is what lets any review tool feed it.

The same holds for relations: the core runs no analyser, only the feed command a repository
points `relations.cmd` at (`docs/relations.md`). And for reproductions: the core records them
(`docs/reproductions.md`); its built-in runner is optional and language-neutral.

No team's names, hosts, products or paths go into the code, the docs, the tests or the commit
messages.

## Layout

```
.claude-plugin/   plugin.json (name, version) and marketplace.json; the repo root is the plugin
bin/review-page   the CLI launcher; lib/main.rb is the entry point
lib/              the CLI (Ruby, standard library only); <name>.ai.md beside a file explains it
lib/page/         the page itself (one index.html, plain JavaScript)
lib/test/         Minitest tests; lib/test/browser/ drives the page in Chromium
server/           the review site (Rust): pages, docs, backups, watch and dispatch
skills/, commands/, hooks/   what Claude Code loads
docs/             the contracts: findings, reproductions, relations
examples/         worked examples of those contracts
scripts/          the version-bump check CI runs, and the sample-page seed
```

## Tests

- Ruby: `ruby lib/test/run_all.rb` (Ruby 3.4 or newer). The browser tests run when `CHROMIUM`
  (a Chromium executable) and `PLAYWRIGHT_CORE` (a `playwright-core` directory) are set, and are
  skipped otherwise. One file: `ruby -Ilib lib/test/<name>_test.rb`.
- Rust: `cargo test --locked` in `server/`.
- A sample page to look at (screenshots, page checks): start a throwaway local server, then
  `ruby scripts/seed-sample-page.rb --site http://127.0.0.1:<port>`. It builds and publishes one
  page with three findings from `lib/test/sample_review.rb` (the fake GitHub and sample data the
  build tests use), prints its URL, runs no tests, and refuses any site that is not localhost,
  127.0.0.1 or ::1.

CI runs both, plus `claude plugin validate`, on every push to `main` and every pull request.
Write the test first, and keep `main` green.

## Versions

Every change outside `.github/`, `docs/`, `examples/`, `scripts/`, `AGENTS.md` and `README.md`
bumps `version` in `.claude-plugin/plugin.json` and adds a `CHANGELOG.md` entry (newest first;
a line starting "Action needed:" is something users must do after updating).
`python3 scripts/check-plugin-version-bump.py <base> <head>` is the check CI runs. A server
release is cut by pushing a `review-page-server-v<version>` tag, which builds the executables
that `server.json` pins by checksum.

Users install from the `stable` branch. When all three checks pass on a push to `main`,
`.github/workflows/promote-stable.yml` fast-forwards `stable` to that commit; nobody pushes
`stable` by hand, so a red `main` never reaches users.

## Changes that need a step on users' machines

A change to how pages, docs or local state are stored ships, in the same commit, with a once-only
step in `AfterUpdate.steps` (`lib/after_update.ai.md`): a new id that is never reused, safe to run
twice, and a success when there is nothing to move. `lib/test/after_update_steps_test.rb` runs
every registered step twice over fixture data; give its fixture something for the new step to
move. Page code needs no step of its own: `page-code` refreshes every page after each update.

## Style

- No code comments; a file's `.ai.md` holds what a reader needs to know about it.
- Minimal diffs: change what the task needs and nothing around it.
- One commit per change, with a message that says why.
