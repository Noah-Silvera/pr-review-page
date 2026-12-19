# schema.rb

The findings file schema, the `discussion` alias, and the written-comment rule.

## Top level

`problems` refuses a missing `pr` (the message shows its shape) and a `commits` entry that is not an object with a `sha`, by index; `commits: null` counts as empty. The `build` command runs it before anything else, so a file without `pr` never reaches the state-dir lookup, and prefixes each problem with the file's path.

## Finding fields: who writes them, when, and what is posted

| Field | Written by | When | On GitHub |
|---|---|---|---|
| `subject`, `label`, `tag`, `confidence`, `behavior_claim` | the review | `findings.json`, before `build`; `findings edit --subject`, `--tag` and `--behavior-claim` after (a replace keeps the live doc) | no |
| `explanation` | the review | `findings.json`; `findings edit --explanation-file` after | no |
| `impact` | the review | `findings.json` (required except praise); `findings edit --impact-file` | no |
| `reproduction_steps` | the review | `findings.json` or `findings edit --steps-file` after walking them on the review app | no |
| `reproduction/<id>-walk` + `walk/<id>-walk-1-<n>` docs | the review | `findings edit --walked` after the walk: a reproduction (`docs/reproductions.md`) with one review-app run, one screenshot doc per step, or no walk docs and the run's `log` holding the `--transcript`. Pages before 1.0.6 hold `steps_walk` + `walk/<id>-<n>` on the finding instead; the page still draws it and a new walk clears it | no |
| `fixwalk/<id>` + `walk/<id>_<head12>-<n>` docs | the review | `fix walk` after the author pushed; the latest fix walk only: `finding`, `head`, `result` (seen\|not_seen), `status` (not_fixed\|fixed), `was` (the walk reproduction's `head` when it reproduced the bug, else nil; `steps_walk` on older pages), `at`, `screenshots`; the finding and its `steps_walk` are never touched | no |
| `check/<id>` | the review | `fix record` after the author pushed; the latest check only: `finding`, `head`, `at`, `verdict` (fixed\|partly\|not_fixed\|conflict\|looks_fixed\|looks_not_fixed\|cant_tell\|checked_in_diff), `decided_by` (a subset of spec, walk, reading, in that order; `[]` when nothing decided), `rungs` (`spec`: `status` fixed\|partly\|not_fixed\|cant_tell\|none, plus `was`, `examples`, `reason` when the head's check has them; `walk`: `status` fixed\|not_fixed\|cant_tell\|none\|not_needed, plus `was`, `screenshots`; `reading`: `status` looks_fixed\|looks_not_fixed\|cant_tell\|checked_in_diff, `text`); the rule is `proof.ai.md`; the finding is never touched | no |
| `call`, `done_at`, `reopened_at` | the page | Agree (`call: {verdict: agree, at, head}` plus `done_at`), Disagree (`call: {verdict: disagree, at, head}`), Mark done (`done_at`), Reopen (`reopened_at`, `call: null`); `lifecycle.rb` reads them with `dropped_at`, `resolved_at`, and the `gh` doc's `resolved_at` (the legacy `seen_at` only counts as the viewer's last message) to give the state (draft\|waiting\|to_check\|done); see `lifecycle.ai.md` | no |
| `place/<collection>_<id>` | `findings place`, and `publish --replace` | after a force-push removed the item's commit; display only: `item` (`findings/f3`), `from` (the item's old commit), `commit` and `line` (nil when outdated), `outdated`, `how` (paired\|blame\|none); the rule is `placement.ai.md`; the item's own `commit` and `line` are never touched | no |
| `pushes/log` | `sync` (every run) | when the PR head moved since the last recorded push, or on the first sync; display only: `pushes`, oldest first, each `n` (from 1), `head`, `before` (nil for the first), `at`, `kind` (opened\|push\|force_push), `source` (timeline\|seen), `commits` (`sha`, `title`, `message` when known, oldest first), `changes` (`sha`, `title`, `kind` new\|rewritten\|rebased\|unchanged, `from` the old sha or nil, `plus`/`minus` row counts, nil when a commit's files are gone, `message_changed` true\|false\|nil, nil when either message is unknown); the rule is `pushes.ai.md` | no |
| `pcommit/<sha>` | `sync` | the first time a commit version is seen that is in neither a stored `pcommit/` doc nor the page's `commits`/`rewritten_commits`; never rewritten: `sha`, `title`, `message` (absent on docs saved before messages were kept), `author`, `files` (`path`, `patch`) | no |
| `relations` (in `review-data.json`) | `build`, and `publish --replace --page-only` (recomputed) | every build; display only: edges between the PR's own files, `from`/`to` (`path`, head `line`), `kind`, `why`, `sure`, `count`, and `basis` on possible rows; the rule is `relations.ai.md` | no |
| `root_cause`, `root_cause_basis` | the review | after the repros and the walk, `findings edit --root-cause-file --root-cause-basis` | no |
| `ask_starters` | the review | `findings.json`: one to three questions, at most 140 characters each; build and round copy them, the page shows them as buttons that fill the Ask Claude box while the finding has no open conversation | no |
| `suggestion`, `suggestion_code` | the review | `findings.json` | only `suggestion_code`, when the reviewer ticks the fix toggle |
| `body` | the reviewer, on the page | any time | yes: the comment |
| `reply_body` (assess docs) | the reviewer, on the page | after a round | yes: the reply |
| `comment` (assess docs) | the reviewer, on the page | a reply to a top-level comment: `issue-<id>` or `review-<id>` in place of `thread`; sync posts it as its own comment at `--apply public` (`sync.ai.md`, "Top-level replies") | no |
| `reply_finalized`, `reply_finalized_at` (assess docs) | the reviewer (Finalize, Unfinalize, Drop) and `sync` | any time | no: the lock; sync only clears it when the reply leaves the pending review |

`build` and `round` write `body: ''` and `claude_body: nil`; nothing drafts a comment or reply. Docs built before 0.7.0 keep their drafted `body`, `claude_body` and `discussion`, and the page and `findings link --page` still handle them (`body` is linked only while it equals `claude_body`).

## The `discussion` alias

`Schema.normalize` renames `discussion` to `explanation` on findings, `merged_from` members and `dropped` entries, without overwriting an existing `explanation`. `findings merge` (`FindingsMerge.read`), `Build.new`, `round` and `findings combine` (decisions) call it once at load, and `Schema.problems` normalises too. Remove it once the hub's review skills write `explanation`.

## `proven`

`root_cause_basis: proven` is refused in a findings file: no repro or walk exists at build time. `findings edit` accepts it only when the site holds a `reproduction` of the finding with `verdict: reproduced` (a seen walk is one), or an older page's `steps_walk.result` is `seen`.

## The written-comment rule

`Schema.written?(text)`: text remains after removing every `<!-- repro:start ID -->…<!-- repro:end ID -->` and `<!-- fix:start ID -->…<!-- fix:end ID -->` block (IDs must match). Sync holds an approved or post-now finding, and an approved reply, that is not written, before it adds a repro block or publishes a repro. The page's `written()` must match it: `test/page_written_rule_test.rb` runs both over the same cases when `node` is available.

## `reproduction/<id>-runner`

The built-in runner's page record from 1.3.0: a general reproduction (`docs/reproductions.md`) named `runner`, made by `Reproduction.from_runner` from the local record and written by `repro upload`. What only the runner needs (published branches, removal fields, `run_files`, `spec_digest`, `change_id`, `expect`) sits in its `runner` object. Readers that still expect the old record shape (the card, sync, `findings check`, the fix plan) take `Reproduction.runner_record(doc)` (the page: `runnerRecord`), which rebuilds it. From 2.0.0 nothing reads a `repro/<id>` doc (only `repro migrate` does, to move it), and sync writes a publish to the runner doc. The fix plan leaves the runner doc out of the "re-run reproduction" list, since its own rung re-runs it.

## `repro/<id>/fix.json`

Written by `repro run --on fix` and by `ReproMoved` when a force-pushed repro no longer reproduces; never read by `ReproStore.list` or `published` (they glob `repro/*.json`, this lives inside the item dir). `ReproUpload` reads it by path and puts its `checks` into the page doc's `fix` map (`Reproduction.from_runner`), keeping fix results the doc already had. `repro/<id>.json` is not touched by a fix check.

```
{ "was":    { "sha": <record subject>, "spec_digest": <sha256 of the record's spec_text>, "run": <record runs.subject> },
  "checks": { "<head sha>": { "run": <run at that head>, "result": "fixed|partly|not_fixed|cant_tell",
                              "examples": [{ "name", "was": "fail", "now": "pass|fail" }], "reason": <cant_tell only>, "at": <iso8601> } } }
```

`ReproJudge.fix(was:, now:)` decides `result` by failure description and class: all was failures pass now is `fixed`; a strict subset still fails is `partly`; the same set is `not_fixed`; a new or differently classed failure, an errored run at the head, or a was run that never failed is `cant_tell`. `was` is refreshed from the record on each check, a second check at the same head replaces that entry, other heads stay. Run output is under `repro/<id>/fix-runs/<head sha>/`.

## Pinned file texts in `review-data.json`

- `build` pins a file's text under `blobs["<sha>:<path>"]` when a GitHub comment (its `commit_id` or `original_commit_id`) or a finding sits on a rewritten commit whose `files` lack that path, e.g. an outdated comment on a commit that only changed `db/sample.sql`. It fetches the text at that commit, carries it from `--previous` without fetching, and pins nothing when the fetch fails.
- The page's `textAt` and `Rewritten.known_text` fall back to that key; `Rewritten.prune` keeps it while its commit stays on the page. Code-link texts share the key shape (`code_links.ai.md`).
- Pinning beats re-pointing the comment to another rewritten commit with the same line: it stays on the commit GitHub names, at the cost of one more text per file and comment commit.

## Dismissed findings

A dismissal is a `findings` doc with `decision: 'dropped'` and `dropped_at`, not from GitHub, and no `deleted_on_github_at`; `dismissed.ai.md` has the rule that keeps one from coming back.

## `raised_at`

`Build` and `round record` stamp each finding doc they create with `raised_at`, the PR head it was raised at (the build's head, the round's `--head`). A replace never rewrites an existing doc, so it keeps the head of the build that first wrote it. `fix plan` leaves out a finding raised at the head it plans for (`proof.ai.md`). A doc written before 2.2.17 has none and is planned as before.

## `fingerprint`

`Build` stamps each Claude finding doc with `fingerprint`, 16 hex characters of its file and its subject normalized (`FindingIdentity`), taken from the findings file, never from the live doc, so a subject the reviewer edits on the page does not change it. A findings entry that carries a 16-hex `fingerprint` (`findings export` writes the doc's) keeps it (`FindingIdentity.carried`), so a file exported after a subject edit still passes the replace's check. `publish --replace` refuses before it touches the page when an incoming finding reuses the id of a page finding with a different fingerprint (`FindingIdentity.collisions`): `findings merge` renumbers ids by position, so a fresh review run lands new findings on old ids and `replace_ops` would otherwise skip them silently. A page finding without a fingerprint (published before 0.42.0) is not checked. The explanation is left out on purpose: `findings link` rewrites it with permalinks between builds.
