---
description: Review a pull request end to end and publish the findings as a review page
argument-hint: <owner/repo/n | PR URL | n> [--static]
---

Review the pull request `$ARGUMENTS` and publish a review page, following the "Review a PR end to end" section of the review-page skill. The procedure is the same whether a person or a script started it. Post nothing to GitHub: no comment, review, reaction or push.

First run `review-page setup status` and act on it as the skill's "Before anything else" section says.

1. Split `$ARGUMENTS` into the reference and the optional `--static`. Run `review-page status <ref> --json` and keep `key` (`owner/repo/number`). If `url` is set or `page` is true, the page already exists: say so with its link and stop. Never replace a page here.
2. `review-page checkout up <key>` prints the checkout directory; keep it as `<dir>`, and remember `mode` from `<state dir>/checkout.json`. Run it from inside your local checkout of the repository, or set `local_dir` for the repository (`review-page config set --repo <owner/repo> local_dir <path>`) when it does not run there (the `auto` mode adds a worktree to that repository). Exit 1 or 3 stops the review: quote the message.
3. `review-page config show --repo <owner/repo>` lists `review.skills` (default `code-review`). Run each skill in it against the pull request, with `<dir>` as the working directory:
   - The first one in this session.
   - Every further one as an independent background subagent, started together, given only the pull request (`<key>`) and `<dir>`. Never give it the first skill's results or findings.
4. Turn each result into its own findings file, outside the repository. A `code-review` report becomes one with `review-page findings from-code-review --input <report.json> --repo <owner/repo> --pr <number> --out <file>`. Any other skill's findings are written in the `findings.json` schema the skill's Publish section describes. A finding is `verified` only if it was checked against the code.
   - When the PR body has a `**Where this fits:**` line, read it (and the ticket's layer file `~/memories/repo/worktree-plans/marketplace/<ticket>/plan-layers.md`, when it exists) and classify each finding per the commit-by-commit-review skill's "Layered PRs" section where that skill is installed (layered-delivery skill for the layer model; without it, a finding that matches what the line says is still left out is deferred). A finding that section classes as deferred to a later layer gets tag `deferred` and `deferred_to` (for example `layer 3 (S2)`).
5. `review-page findings merge --out findings.json --candidates candidates.json --source <skill>=<file>...`, one `--source` for each skill's file (ids renumbered, exact duplicates dropped, every finding stamped `found_by`, schema checked). Exit 1 prints the problems: fix the inputs and rerun.
   - When `candidates.json` is `[]`, go on to step 6. Otherwise each entry is a group of finding ids that different skills reported on nearby lines of the same file and commit. Read the members of each group and judge it: the same issue only when the members have the same root cause AND the same fix. Two findings on one line with different causes or different fixes stay separate.
   - Write `decisions.json` with one entry for each group judged the same: `{"ids": ["f2", "f5"], "subject": "<combined subject>", "discussion": "<combined discussion>"}`. The discussion keeps every rule citation from the members. The first id is the finding that is kept.
   - Run `review-page findings combine --findings findings.json --decisions decisions.json --out findings.json`. It keeps the most severe label, the best confidence and `blocking` if any member was, and records the absorbed findings as `merged_from`. Skip it when no group was judged the same. Exit 1 prints the problems: fix `decisions.json` and rerun.
   - List every combine in the final output: the ids, the skills and the combined subject.
6. `review-page build --findings findings.json`, then `review-page publish --key <key>`. Publish is create-only: if it refuses because the page exists, say so and stop. Never pass `--replace`. Give the link it prints.
7. Reproductions, unless `--static` was given: run `review-page settings get repro_eager`. Only when it prints yes, attempt a repro for each finding a spec could show, as the skill's "Reproduce findings" section says (`settings get repro_attempts` attempts at most), then `review-page repro upload <key>`. Exit 3 from `settings get` means it could not be asked: attempt nothing and say so. With `--static`, with `repro_eager` off, or when `repro.runner` is `none` for the repository, attempt none.
8. `review-page checkout finish <key>` only when the checkout's mode was `auto`. A command-mode checkout is left for its owner.
9. Finish with exactly one last line, `REPROS=<reproduced>/<attempted>` (`REPROS=0/0` when none were attempted), preceded by the page link and the number of findings.
